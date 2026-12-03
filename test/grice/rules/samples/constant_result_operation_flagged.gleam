//// Every form constant-result-operation reports, one per function, on a
//// project whose target is Erlang. On one whose target is JavaScript, it
//// reports only the Bool forms, before `product`. These functions never
//// run: the module is here to be linted, and compiled by every build with
//// `--warnings-as-errors`, which shows the compiler is silent on it.

import gleam/io
import gleam/list

pub type Point {
  Point(x: Int, y: Int)
}

pub fn check(count: Int) -> Bool {
  count > 1
}

pub fn check_name(name: String) -> Bool {
  name != ""
}

/// `False` after a variable, which runs first.
pub fn and_false(ready: Bool) -> Bool {
  ready && False
}

/// `False` first, so the variable never runs.
pub fn false_and(ready: Bool) -> Bool {
  False && ready
}

/// `True` after a comparison, which runs first.
pub fn or_true(count: Int) -> Bool {
  count > 1 || True
}

/// `True` first, so the call never runs.
pub fn true_or(count: Int) -> Bool {
  True || check(count)
}

/// A call that runs first, which the hint keeps.
pub fn call_and_false(count: Int) -> Bool {
  check(count) && False
}

/// Negated `True`.
pub fn not_true() -> Bool {
  !True
}

/// Negated `False`.
pub fn not_false() -> Bool {
  !False
}

/// A block with an effect, which the hint keeps, with “café” before it
/// and in it.
pub fn block_and_false(ready: Bool) -> Bool {
  {
    io.println("café")
    ready
  }
  && False
}

/// A bit array in a comparison, whose segments can fail.
pub fn bits_and_false(count: Int) -> Bool {
  <<0:size(count)>> == <<>> && False
}

/// Float arithmetic, which raises on Erlang when it overflows.
pub fn float_or_true(size: Float) -> Bool {
  size *. 2.0 >. 1.0 || True
}

/// A concatenation, which raises on JavaScript for a string past its
/// length limit.
pub fn concatenation_and_false(name: String) -> Bool {
  name <> "a" == "" && False
}

/// A call with “é” in it and before it on its line, which the hint keeps
/// exactly.
pub fn non_ascii_and_false(name: String) -> Bool {
  name == "é" || check_name("é") && False
}

/// A call whose string crosses the hint's wrapping margin, which wraps
/// whole.
pub fn long_and_false() -> Bool {
  check_name("a message whose words cross the margin") && False
}

/// A call with a backtick in it, which the hint names rather than writes.
pub fn backtick_and_false() -> Bool {
  check_name("a `quoted` word") && False
}

/// A product with 0, on Erlang.
pub fn product(count: Int) -> Int {
  count * 0
}

/// 0 first.
pub fn zero_first(point: Point) -> Int {
  0 * point.x
}

/// 0 in another spelling.
pub fn spelled_zero(count: Int) -> Int {
  count * 0x0
}

/// A call that runs first, which the hint keeps.
pub fn call_times_zero(items: List(Int)) -> Int {
  list.length(items) * 0
}

/// A product inside a sum.
pub fn in_a_sum(total: Int, count: Int) -> Int {
  total + { count * 0 }
}
