import Lake
import LeanExport.Basic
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

def skipIR (libs : Array LeanLib) : FetchM (Names × Array Module) := do
  let mut todo := #[]
  for lib in libs do
    let mods ← (← lib.modules.fetch).await
    if mods.isEmpty then error s!"no modules in library {lib.name}"
    todo := todo ++ mods.map (·, false)
  let mut modules := #[]
  let mut seen : Names := {}
  let mut needed : Names := {}
  let mut fast : Names := {}
  while h : todo.size > 0 do
    let (m, force) := todo.back
    todo := todo.pop
    if needed.contains m.name || (seen.contains m.name && !force) then continue
    let input ← (← m.input.fetch).await
    let force := force || !input.header.isModule || m.shouldPrecompile || m.shouldPrecompileImports
    if !seen.contains m.name then modules := modules.push m
    seen := seen.insert m.name
    if force then
      needed := needed.insert m.name
      fast := fast.erase m.name
    else fast := fast.insert m.name
    for imp in input.imports do
      if let some dep := imp.module? then
        if dep.pkg.wsIdx == 0 then
          todo := todo.push (dep, force || imp.isMeta || imp.importAll)
  return (fast, modules)

-- Leave explicit diagnostics and strict builds alone. Otherwise, proof
-- verification does not need default lint sets. Both options go into Lake's
-- trace so a subsequent normal build restores its own diagnostics and code.
def checkOptions (m : Module) (defer : Bool) : Array Lean.LeanOption := Id.run do
  let opts := m.leanOptions.values
  let mut args := m.lib.config.leanOptions
  let explicit := [`linter.all, `weak.linter.all, `warningAsError, `weak.warningAsError]
  unless explicit.any opts.contains || (m.leanArgs ++ m.weakLeanArgs).any
      (fun a => a.contains "warningAsError" || a.contains "linter.all=") do
    args := args.push ⟨`linter.all, .ofBool false⟩
  unless opts.contains `Elab.async || opts.contains `weak.Elab.async ||
      (m.leanArgs ++ m.weakLeanArgs).any (·.contains "Elab.async=") do
    args := args.push ⟨`Elab.async, .ofBool false⟩
  if defer then args := args.push ⟨`compiler.postponeCompile, .ofBool true⟩
  return args

-- Give each process one worker while Lake schedules the independent files.
def elaboration : ModuleFacetConfig Module.elabArtsFacet :=
  mkFacetJobConfig fun m => do
    if m.pkg.wsIdx != 0 || (m.leanArgs ++ m.weakLeanArgs).any
        (fun arg => arg.startsWith "-j" || arg.startsWith "--threads") then
      return ← Module.elabArtsFacetConfig.run m
    let cfg := { m.lib.config with moreLeanArgs := m.lib.config.moreLeanArgs.push "-j1" }
    Module.elabArtsFacetConfig.run { m with lib := { m.lib with config := cfg } }

-- A single bundle for frequently reused executable imports. A consumer must
-- transitively import every member, and no extra C generation is requested.
structure Bundle where
  code : Array Module := #[]
  users : Names := {}

def chooseBundle (mods : Array Module) (fast : Names) : FetchM Bundle := do
  if mods.size < 128 then return {}
  let mut counts : Std.HashMap Lean.Name Nat := {}
  let mut modules : Lean.NameMap Module := {}
  let mut closures := #[]
  for m in mods do
    let imports ← (← m.transImports.fetch).await
    closures := closures.push (m, imports)
    for dep in imports do
      if fast.contains dep.name then continue
      if !counts.contains dep.name then modules := modules.insert dep.name dep
      counts := counts.alter dep.name fun c => some (c.getD 0 + 1)
  let mut code := #[]
  let mut names : Names := {}
  for (name, m) in modules do
    if counts.getD name 0 * 8 < mods.size * 7 then continue
    if m.shouldPrecompile || m.shouldPrecompileImports then return {}
    code := code.push m
    names := names.insert name
  if code.isEmpty then return {}
  let mut users : Names := {}
  for (m, imports) in closures do
    if imports.size < code.size then continue
    let hits := imports.foldl (init := 0) fun n d => if names.contains d.name then n + 1 else n
    if hits == code.size then users := users.insert m.name
  if users.size < 4 * code.size then return {}
  return { code, users }

def makeBundle (dir : System.FilePath) (code : Array Module) : FetchM (Job Dynlib) := do
  let root ← getLeanSysroot
  let objects ← code.mapIdxM fun i m => do
    let obj := dir / s!"{i}.o"
    (← m.c.fetch).mapM fun c => do
      proc { cmd := "cc", args := #["-O0", "-w", "-fPIC", "-fno-strict-aliasing",
        "-I", (root / "include").toString, "-c", c.toString, "-o", obj.toString] }
      return obj.toString
  withRegisterJob "native imports" do
    (Job.collectArray objects).mapM fun files => do
      let lib := root / "lib" / "lean"
      let path := dir / "libCheckImports.so"
      let args := #["-shared", "-o", path.toString] ++ files ++
        #["-L", lib.toString, "-lLake_shared", "-lleanshared", "-lm", "-Wl,-z,defs", s!"-Wl,-rpath,{lib}"]
      proc { cmd := "cc", args }
      return { path, name := "CheckImports" }

def presetup (fast users : Names) (shared : Option (Job Dynlib)) : ModuleFacetConfig Module.presetupFacet :=
  mkFacetJobConfig (buildable := false) fun m => do
    if m.pkg.wsIdx != 0 then return ← Module.presetupFacetConfig.run m
    let cfg := { m.lib.config with leanOptions := checkOptions m (fast.contains m.name) }
    let base ← Module.presetupFacetConfig.run { m with lib := { m.lib with config := cfg } }
    let some shared := shared | return base
    if !users.contains m.name then return base
    return base.zipWith (sync := true) (fun p d => { p with
      dynlibs := p.dynlibs.push d
      trace := p.trace.mix (.ofHash (pureHash "Lean.jl/native-imports/1") "native imports") }) shared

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

/-- Preserve the exact paths Lake selected, including split and cached artifacts. -/
def importParts (a : ModuleOutputArtifacts) : Lean.ImportArtifacts :=
  let paths := fun (xs : Array (Option Artifact)) => xs.filterMap (·.map (·.path))
  let oleans := paths #[some a.olean, a.oleanServer?, a.oleanPrivate?]
  let ir := paths #[a.irSig?, a.ir?]
  .ofArrays (if ir.isEmpty then #[oleans] else #[oleans, ir])

abbrev Modules := Lean.NameMap Lean.ImportArtifacts

structure Built where
  parts : Modules := {}
  localMods : Array Lean.Name := #[]

def collectModules (targets : Job Unit) : FetchM (Job Built) := do
  let root := (← getWorkspace).root.keyName
  targets.mapM fun _ => do
    let mut modules : Built := {}
    for ⟨key, job⟩ in ← getThe BuildStore do
      match key, job with
      | .packageModuleFacet pkg name facet, job =>
        if h : facet = Module.elabArtsFacet then
          let job : Job ModuleOutputArtifacts := cast (by simp [BuildData, h]) job
          let some arts ← job.wait? | error s!"missing artifacts for {name}"
          if modules.parts.contains name then error s!"ambiguous module {name}"
          modules := { modules with parts := modules.parts.insert name (importParts arts) }
          if pkg == root then modules := { modules with localMods := modules.localMods.push name }
      | _, _ => pure ()
    if modules.localMods.isEmpty then error "no local modules built"
    return modules

-- Import private parts as well. Public views can weaken theorems to axioms.
def dump (ws : Workspace) (mods : Built) (manifest : System.FilePath) : IO Unit := do
  Lean.initSearchPath ws.lakeEnv.lean.sysroot ws.augmentedLeanPath
  let imports := mods.localMods.map fun name => {module := name : Lean.Import}
  let env ← Lean.importModules imports {} (arts := mods.parts)
  let mut roots := #[]
  for name in mods.localMods do
    let some idx := env.getModuleIdx? name | throw <| IO.userError s!"missing module {name}"
    for info in env.header.moduleData[idx.toNat]!.constants do
      if !info.isUnsafe && !info.isPartial then roots := roots.push info.name
  let act : LeanExport.M Unit := do
    LeanExport.initState env
    LeanExport.dumpMetadata
    let mut ids := #[]
    for name in roots do
      modify fun st => { st with noMDataExprs := {} }
      LeanExport.dumpConstant name
      let some id := (← get).visitedNames[name]? | throw <| IO.userError s!"missing export {name}"
      ids := ids.push (toString id)
    IO.FS.writeFile manifest (String.intercalate "\n" ids.toList)
  StateT.run' (act { env }) { visitedExprs := Std.HashMap.emptyWithCapacity 4096 }

def withFacets (ws : Workspace) (job : FetchM α) : FetchM α :=
  FetchM.ofFn fun fetch pkg stack store ctx log =>
    job.toFn fetch pkg stack store { ctx with toContext := mkLakeContext ws } log

def build (libs : Array LeanLib) (dir : System.FilePath) : FetchM (Job Built) := do
  let (fast, mods) ← skipIR libs
  logInfo s!"checking libraries, deferring code generation for {fast.size} modules"
  let ws := ((← getWorkspace).addModuleFacetConfig elaboration).addModuleFacetConfig (exports fast)
  let plan ← chooseBundle mods fast
  let shared ← if plan.code.isEmpty then pure none else do
    logInfo s!"compiling {plan.code.size} common imports for {plan.users.size} modules"
    some <$> withFacets (ws.addModuleFacetConfig (presetup fast {} none)) (makeBundle dir plan.code)
  withFacets (ws.addModuleFacetConfig (presetup fast plan.users shared)) do
    collectModules (Job.mixArray (← libs.mapM (fun lib => lib.elabArts.fetch)))

end CheckBuild

def compileLibs (tmp : System.FilePath) (args : List String) : IO (Workspace × CheckBuild.Built) := do
  let dir :: names := args | throw <| IO.userError "missing sysroot"
  let lean ← LeanInstall.get dir (collocated := true)
  let opts : LakeOptions := {
    leanInstall? := some lean, lakeInstall? := some (LakeInstall.ofLean lean),
    elanInstall? := ← findElanInstall? }
  let config ← opts.mkLoadConfig.toIO fun e => IO.userError (toString e)
  let some ws ← (loadWorkspace config).toBaseIO | throw <| IO.userError "workspace load failed"
  let libs ← CheckBuild.selectLibs ws.root names
  let mods ← ws.runBuild (CheckBuild.build libs tmp) { showSuccess := true, failFast := true, out := .stdout }
  return (ws, mods)

def main (args : List String) : IO Unit := do
  let manifest :: rest := args | throw <| IO.userError "missing manifest"
  let (ws, mods) ← IO.FS.withTempDir fun tmp => do IO.withStdout (← IO.getStderr) (compileLibs tmp rest)
  CheckBuild.dump ws mods manifest
