-- Compiled into the pinned LeanExport.Basic in a temporary directory. Keep
-- the official dependency walk, normalization and all non-application records.
@[extern "jllean_expr_find"]
opaque findExpr (e : @& Expr) (hash : UInt64) : IO Nat

@[extern "jllean_expr_insert"]
opaque insertExpr (e : @& Expr) (hash : UInt64) : IO Nat

@[extern "jllean_write_app"]
opaque writeApp (id fn arg : @& Nat) : IO Unit

@[inline]
def indexExpr (e : Expr) (visit : Expr → M Nat) (record : M Json) : M Nat := do
  let known ← findExpr e (hash e)
  if known != 0 then return known - 1
  if let .app f a := e then
    let fn ← visit f
    let arg ← visit a
    let id ← insertExpr e (hash e)
    writeApp id fn arg
    return id
  let obj ← record
  let id ← insertExpr e (hash e)
  IO.println (obj.setObjVal! "ie" id).compress
  return id
