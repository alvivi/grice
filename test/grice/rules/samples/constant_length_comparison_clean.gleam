//// Comparisons constant-length-comparison leaves alone. These functions
//// never run.

import gleam/list
import gleam/string

const floor = -1

/// A length compared so the result depends on it.
pub fn fixed(items: List(Int)) -> Bool {
  list.length(items) == 3
}

/// An emptiness check, which no-length-for-emptiness reports.
pub fn not_empty(items: List(Int)) -> Bool {
  list.length(items) >= 1
}

/// Another emptiness check, of a string.
pub fn empty_name(name: String) -> Bool {
  string.length(name) <= 0
}

/// A comparison with a positive number.
pub fn longer_than_two(items: List(Int)) -> Bool {
  list.length(items) > 2
}

/// A comparison with a named constant, not a literal.
pub fn above_floor(items: List(Int)) -> Bool {
  list.length(items) > floor
}

/// A function of this module named like the stdlib's, which may return a
/// negative number.
pub fn length(items: List(Int)) -> Int {
  list.length(items) - 1
}

/// A call of the function above.
pub fn local_length(items: List(Int)) -> Bool {
  length(items) >= 0
}

/// Two lengths compared with each other.
pub fn as_long(items: List(Int), others: List(Int)) -> Bool {
  list.length(items) >= list.length(others)
}
