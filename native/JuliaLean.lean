import Lean
import LeanExport.Basic

/- The only version-dependent interface to the official frontend. Keep the
   environment, parser snapshots and their ownership on the Lean side. -/
namespace JuliaLean
open Lean

-- Just as in LeanExport.initState, associate each inductive with *all* its
-- recursors, including those generated for mutual and nested inductives.
private def addRecursors (m : NameMap NameSet) (_ : Name) (info : ConstantInfo) : NameMap NameSet :=
  match info with
  | .recInfo r => r.all.foldl (fun map ind =>
      map.alter ind fun names => some ((names.getD {}).insert r.name)) m
  | _ => m

private def indexImports (env : Environment) : NameMap NameSet := Id.run do
  let mut index := {}
  for (n, info) in env.constants do
    index := addRecursors index n info
  return index

structure Snapshot where
  importedRecursors : Thunk (NameMap NameSet)
  state : Elab.Command.State
  edit? : Option Elab.IncrementalState := none

abbrev Result := Option Snapshot × String

private def diagnostics (msgs : MessageLog) : IO String := do
  let text := String.join (← msgs.toList.mapM (·.toString))
  if msgs.hasErrors then throw (IO.userError text)
  return text

-- The host serializes calls and initializes exactly one import graph.
private unsafe def start (path header : String) : IO Result := do
  searchPathRef.set (System.SearchPath.parse path)
  let ctx := Parser.mkInputContext header "<imports>"
  let (stx, ps, msgs) ← Parser.parseHeader ctx
  let _ ← diagnostics msgs
  unless ps.pos == header.rawEndPos do throw (IO.userError "invalid import header")
  enableInitializersExecution
  let opts := Elab.async.set {} false
  let (env, msgs) ← Elab.processHeader stx opts msgs ctx (mainModule := `JuliaInput)
  let out ← diagnostics msgs
  let importedRecursors := Thunk.mk fun _ => indexImports env
  return (some { importedRecursors, state := Elab.Command.mkState env {} opts }, out)

private def run (base : Snapshot) (file source : String) (edit : Bool)
    (old? : Option Snapshot) : IO Result := do
  let ctx := Parser.mkInputContext source file
  let (out, st) ← IO.FS.withIsolatedStreams do
    Elab.IO.processCommandsIncrementally ctx {} base.state (old?.bind (·.edit?))
  let messages ← diagnostics st.commandState.messages
  -- Preserve scopes, options, name generation and the environment across snippets.
  let state := { st.commandState with
    messages := {}, infoState := {}, traceState := {},
    snapshotTasks := #[], codeQualityEntryTasks := #[], prevLinterStates := none }
  return (some { base with state, edit? := if edit then some st else none }, out ++ messages)

-- The CLI starts with room for ten million expressions. For small interactive
-- selections let the same LeanExport hash tables grow with the actual closure.
private def dumpSelection (snap : Snapshot) (roots : List Name) : IO Unit := do
  let env := snap.state.env
  let state : LeanExport.State := {
    visitedNames := (Std.HashMap.emptyWithCapacity 512).insert .anonymous 0
    visitedLevels := (Std.HashMap.emptyWithCapacity 64).insert .zero 0
    visitedExprs := Std.HashMap.emptyWithCapacity 2048
    noMDataExprs := {}
    -- Only stage two can change after import. A branch may introduce its own recursors.
    recursorMap := env.constants.foldStage2 addRecursors snap.importedRecursors.get
  }
  let dump : LeanExport.M Unit := do
    LeanExport.dumpMetadata
    for name in roots do
      modify fun st => { st with noMDataExprs := {} }
      LeanExport.dumpConstant name
  StateT.run' (dump { env }) state

private def exportSelection (snap : Snapshot) (names : String) : IO Result := do
  let roots := (names.splitOn "\n").map String.toName
  for name in roots do
    let some decl := snap.state.env.find? name | throw (IO.userError s!"unknown declaration {name}")
    if decl.isUnsafe then throw (IO.userError s!"unsafe declaration {name}")
  let (data, _) ← IO.FS.withIsolatedStreams (dumpSelection snap roots) false
  return (none, data)

-- The C shim unwraps IO (Except String (Option Snapshot × String)).
@[export julia_lean_request]
unsafe def request (op : String) (base old : Option Snapshot) (arg source : String) :
    IO (Except String Result) := do
  try
    if op == "start" then return .ok (← start arg source)
    let some snap := base | return .error "missing base environment"
    match op with
    | "run" | "edit" => return .ok (← run snap arg source (op == "edit") old)
    | "export" => return .ok (← exportSelection snap arg)
    | "contains" => return .ok (none, toString (snap.state.env.contains arg.toName))
    | _ => return .error s!"unknown frontend operation {op}"
  catch ex => return .error (toString ex)

end JuliaLean
