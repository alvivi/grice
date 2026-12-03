//// Every form random-always-zero reports, one per function. These
//// functions never run: the module is here to be linted, and compiled by
//// every build with `--warnings-as-errors`, which shows the compiler is
//// silent on it.

import gleam/float
import gleam/int.{random}

/// An Int below 1.
pub fn below_one() -> Int {
  int.random(1)
}

/// An Int scaled by 0.
pub fn scaled_by_zero() -> Int {
  int.random(0)
}

/// 1 in another spelling, unqualified.
pub fn unqualified() -> Int {
  random(0x1)
}

/// A piped bound.
pub fn piped_bound() -> Int {
  1 |> int.random
}

/// A random Float truncated.
pub fn truncated() -> Int {
  float.truncate(float.random())
}

/// A random Float piped into the truncation.
pub fn piped_truncation() -> Int {
  float.random() |> float.truncate
}

/// A random Float piped into the truncation, with parentheses.
pub fn piped_truncation_call() -> Int {
  float.random() |> float.truncate()
}
