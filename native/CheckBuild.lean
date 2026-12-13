import Lake
import Lake.CLI.Main
open Lake

namespace CheckBuild

def selectLibs (pkg : Package) (names : List String) : IO (Array LeanLib) := do
  if names.isEmpty then
    let libs := pkg.defaultTargets.filterMap pkg.findLeanLib?
    if libs.isEmpty then throw <| IO.userError "no default libraries, specify a lean_lib name"
    return libs
  names.toArray.mapM fun name => do
    let some lib := pkg.findLeanLib? name.toName
      | throw <| IO.userError s!"unknown library {name}"
    return lib

abbrev Names := Lean.NameSet

-- Start with Lake's actual library globs and parsed headers. A meta import can
-- require executable code throughout its transitive imports. Propagate the
-- stronger requirement even when a plain edge reached a dependency first.
-- For import all, non-module files and native precompilation we conservatively
-- keep all dependencies as well. Never change a dependency package's options.

def skipIR (libs : Array LeanLib) : FetchM Names := do
  let mut todo := #[]
  for lib in libs do
    let mods ← (← lib.modules.fetch).await
    if mods.isEmpty then error s!"no modules in library {lib.name}"
    todo := todo ++ mods.map (·, false)
  let mut seen : Names := {}
  let mut needed : Names := {}
  let mut fast : Names := {}
  while h : todo.size > 0 do
    let (m, force) := todo.back
    todo := todo.pop
    if needed.contains m.name || (seen.contains m.name && !force) then continue
    let input ← (← m.input.fetch).await
    let force := force || !input.header.isModule || m.shouldPrecompile || m.shouldPrecompileImports
    seen := seen.insert m.name
    if force then
      needed := needed.insert m.name
      fast := fast.erase m.name
    else fast := fast.insert m.name
    for imp in input.imports do
      if let some dep := imp.module? then
        if dep.pkg.wsIdx == 0 then
          todo := todo.push (dep, force || imp.isMeta || imp.importAll)
  return fast

-- Let Lake include this option in the module trace, so an ordinary build
-- knows to rebuild the missing code without a manual clean.
def presetup (fast : Names) : ModuleFacetConfig Module.presetupFacet :=
  mkFacetJobConfig (buildable := false) fun m => do
    if m.pkg.wsIdx != 0 || !fast.contains m.name then return ← Module.presetupFacetConfig.run m
    let cfg := m.lib.config
    let cfg := { cfg with leanOptions := cfg.leanOptions.push ⟨`compiler.postponeCompile, .ofBool true⟩ }
    Module.presetupFacetConfig.run { m with lib := { m.lib with config := cfg } }

-- Lake 4.36 normally requests IR even for a data-only import (also serves
-- the editor). Only plain importers can reach this projection, so export
-- the real public olean with its public dependency trace.
def exports (fast : Names) : ModuleFacetConfig Module.metaExportInfoFacet :=
  mkFacetJobConfig (buildable := false) fun m => do
    if m.pkg.wsIdx != 0 || !fast.contains m.name then return ← Module.metaExportInfoFacetConfig.run m
    (← m.exportInfo.fetch).mapM (sync := true) fun i => do
      return { i with
        metaArtsTrace := i.artsTrace, irSigArtsTrace := i.artsTrace, allArts := i.arts
        allArtsTrace := i.artsTrace, metaTransTrace := i.transTrace, allTransTrace := i.transTrace
        legacyTransTrace := i.transTrace, irSigTransTrace := i.transTrace }

def build (libs : Array LeanLib) : FetchM (Job Unit) := do
  let fast ← skipIR libs
  logInfo s!"checking libraries, deferring code generation for {fast.size} modules"
  let ws := ((← getWorkspace).addModuleFacetConfig (presetup fast)).addModuleFacetConfig (exports fast)
  let targets : FetchM (Job Unit) := do
    Job.mixArray <$> libs.mapM (fun lib => lib.elabArts.fetch)
  return ← FetchM.ofFn fun fetch pkg stack store ctx log =>
    targets.toFn fetch pkg stack store { ctx with toContext := mkLakeContext ws } log

end CheckBuild

def main (args : List String) : IO Unit := do
  let dir :: names := args | throw <| IO.userError "missing sysroot"
  let lean ← LeanInstall.get dir (collocated := true)
  let opts : LakeOptions := {
    leanInstall? := some lean, lakeInstall? := some (LakeInstall.ofLean lean),
    elanInstall? := ← findElanInstall? }
  let config ← opts.mkLoadConfig.toIO fun e => IO.userError (toString e)
  let some ws ← (loadWorkspace config).toBaseIO | throw <| IO.userError "workspace load failed"
  let libs ← CheckBuild.selectLibs ws.root names
  ws.runBuild (CheckBuild.build libs) { showSuccess := true, failFast := true, out := .stdout }
