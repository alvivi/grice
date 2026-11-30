//// The known name closest to one grice doesn't know, for the "Did you
//// mean" question that leads the hint of a diagnostic about it.
////
//// Names are compared by their Levenshtein distance in graphemes, and a
//// name is close enough within a limit of a third of the unknown name's
//// length in graphemes, and the limit is at least one: rustc's threshold
//// for its suggestions, which counts Unicode scalars, adapted to
//// graphemes. Names compare as written, so case counts.

import gleam/int
import gleam/list
import gleam/order
import gleam/pair
import gleam/result
import gleam/string

/// The name of `known` closest to `name`, if one is close enough. On a tie,
/// the first in alphabetical order.
pub fn closest(
  to name: String,
  among known: List(String),
) -> Result(String, Nil) {
  let limit = int.max(string.length(name), 3) / 3
  known
  |> list.map(fn(candidate) { #(distance(name, candidate), candidate) })
  |> list.filter(fn(candidate) { candidate.0 <= limit })
  |> list.sort(fn(left, right) {
    int.compare(left.0, right.0)
    |> order.break_tie(string.compare(left.1, right.1))
  })
  |> list.first
  |> result.map(pair.second)
}

/// The fewest insertions, deletions and substitutions of a grapheme that
/// turn one name into the other.
pub fn distance(between left: String, and right: String) -> Int {
  // One row of the edit table at a time: each holds the distances from a
  // prefix of `left` to every prefix of `right`, the empty one first. Each
  // next distance is the cheapest of a deletion, from the one above, an
  // insertion, from the one before it, and a substitution or a match, from
  // the one diagonally above.
  let right = string.to_graphemes(right)
  let first = [0, ..list.index_map(right, fn(_grapheme, index) { index + 1 })]
  string.to_graphemes(left)
  |> list.index_fold(first, fn(above, grapheme, index) {
    let row =
      list.zip(right, list.window_by_2(above))
      |> list.scan(index + 1, fn(before, cell) {
        let #(other, #(diagonal, up)) = cell
        let substitution = case other == grapheme {
          True -> diagonal
          False -> diagonal + 1
        }
        int.min(int.min(up + 1, before + 1), substitution)
      })
    [index + 1, ..row]
  })
  |> list.last
  |> result.unwrap(0)
}

/// "Did you mean `<name>`?", with the name of `known` closest to `name`, if
/// one is close enough.
pub fn question(
  for name: String,
  among known: List(String),
) -> Result(String, Nil) {
  closest(to: name, among: known)
  |> result.map(fn(found) { "Did you mean `" <> found <> "`?" })
}

/// `hint`, led by `question`'s question when there is one.
pub fn hint(
  hint: String,
  for name: String,
  among known: List(String),
) -> String {
  case question(for: name, among: known) {
    Ok(question) -> question <> " " <> hint
    Error(Nil) -> hint
  }
}
