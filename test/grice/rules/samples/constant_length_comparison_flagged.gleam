//// Every form constant-length-comparison reports, one per function.
//// These functions never run: the module is here to be linted, and
//// compiled by every build with `--warnings-as-errors`, which shows the
//// compiler is silent on it. `gleam/string` is imported under an alias
//// and `list.length` also unqualified, and the rule finds them by what
//// they resolve to.

import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/list.{length}
import gleam/set.{type Set}
import gleam/string as text

/// At least 0, always True.
pub fn at_least_zero(items: List(Int)) -> Bool {
  list.length(items) >= 0
}

/// Below 0, always False.
pub fn below_zero(items: List(Int)) -> Bool {
  list.length(items) < 0
}

/// Above a negative number, always True.
pub fn above_negative(items: List(Int)) -> Bool {
  list.count(items, fn(item) { item > 1 }) > -1
}

/// At least a negative number, always True.
pub fn at_least_negative(name: String) -> Bool {
  text.length(name) >= -2
}

/// Not a negative number, always True.
pub fn not_negative(name: String) -> Bool {
  text.byte_size(name) != -1
}

/// At most a negative number, always False.
pub fn at_most_negative(bits: BitArray) -> Bool {
  bit_array.byte_size(bits) <= -1
}

/// Equal to a negative number, always False.
pub fn equal_to_negative(entries: Dict(String, Int)) -> Bool {
  dict.size(entries) == -1
}

/// The literal first, as `set.size(members) >= 0`: always True.
pub fn literal_first(members: Set(Int)) -> Bool {
  0 <= set.size(members)
}

/// The literal first, as `list.length(items) < -1`: always False.
pub fn literal_first_false(items: List(Int)) -> Bool {
  -1 > list.length(items)
}

/// A piped length.
pub fn piped(items: List(Int)) -> Bool {
  items |> list.length >= 0
}

/// A piped count, with a labelled predicate.
pub fn piped_count(items: List(Int)) -> Bool {
  items |> list.count(where: fn(item) { item > 1 }) >= 0x0
}

/// An unqualified length.
pub fn unqualified(items: List(Int)) -> Bool {
  length(items) >= 0
}

/// An assertion that checks nothing.
pub fn asserted(items: List(Int)) -> Nil {
  assert list.length(items) >= 0
}
