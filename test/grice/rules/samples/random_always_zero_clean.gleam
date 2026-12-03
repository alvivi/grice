//// Random numbers random-always-zero leaves alone. These functions never
//// run.

import gleam/float
import gleam/int

/// 0 or 1.
pub fn coin() -> Int {
  int.random(2)
}

/// A bound from a parameter.
pub fn below(bound: Int) -> Int {
  int.random(bound)
}

/// A random Float scaled before it's truncated.
pub fn scaled() -> Int {
  float.truncate(float.random() *. 6.0)
}

/// A random Float rounded, which gives 0 or 1.
pub fn rounded() -> Int {
  float.round(float.random())
}

/// A function of this module named like the stdlib's.
pub fn random(bound: Int) -> Int {
  bound
}

/// A call of the function above.
pub fn local_random() -> Int {
  random(1)
}
