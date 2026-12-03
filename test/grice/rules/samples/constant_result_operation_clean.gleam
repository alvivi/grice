//// Operations constant-result-operation leaves alone, and the edits its
//// hints suggest. These functions never run.

import gleam/list

/// Neither side is a constant.
pub fn both(ready: Bool, done: Bool) -> Bool {
  ready && done
}

/// `True` with `&&` and `False` with `||` give the other side.
pub fn neutral(ready: Bool, done: Bool) -> Bool {
  { True && ready } || { False || done }
}

/// A product with 1.
pub fn times_one(count: Int) -> Int {
  count * 1
}

/// Float arithmetic, which isn't read.
pub fn float_times_zero(size: Float) -> Float {
  size *. 0.0
}

/// In a guard, an operand that raises on Erlang makes the guard fail, so
/// this gives 2 on Erlang for a large `x`, and 1 on JavaScript.
pub fn guarded(x: Float) -> Int {
  case x {
    _ if x *. x >. 0.0 || True -> 1
    _ -> 2
  }
}

/// Another guard, left alone like every guard.
pub fn guarded_false(count: Int) -> Int {
  case count {
    _ if count > 1 && False -> 1
    _ -> 2
  }
}

/// The edit for a call that runs first, kept with `let _`.
pub fn kept(items: List(Int)) -> Int {
  {
    let _ = list.length(items)
    0
  }
}

/// The edit for `False && ready`, whose dropped operand was all that fixed
/// the parameter's type, so it's annotated.
pub fn never_checked(_ready: Bool) -> Bool {
  False
}
