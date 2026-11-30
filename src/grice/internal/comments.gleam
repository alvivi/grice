//// The comments of a Gleam source, found without lexing it.
////
//// glance keeps no comments, so they're found here, as glexer 2.5, the
//// lexer glance uses, finds them: a `//` outside a string literal starts a
//// comment, and one inside a string doesn't. Only strings and comments are
//// read; everything else is skipped, a stretch at a time.
////
//// For a source glance parses, the scanner finds the comments glexer
//// finds, with the same kinds, starts and texts. On a source glance
//// rejects, they may differ: glexer reads a character it doesn't expect
//// together with the slash after it, so in `"\u{600}// x"` it finds no
//// comment where the scanner finds one. grice reads comments only for a
//// module that parsed, so that can't change its output, and the scanner
//// isn't meant to grow into a lexer for code that doesn't parse.

import gleam/list
import gleam/result
import gleam/string
import grice/internal/line_index.{type Units}
import splitter.{type Splitter}

/// A comment of the source.
pub type Found {
  Found(
    kind: Kind,
    /// Where its marker starts, in the units `scan` was given.
    start: Int,
    /// The length of its marker: 2 for `//`, 3 for `///` and 4 for `////`.
    marker: Int,
    /// What follows the marker on its line, without the line ending.
    text: String,
  )
}

/// What a comment's first slashes make it.
pub type Kind {
  /// `//`.
  Regular
  /// `///`.
  Doc
  /// `////`, or more slashes: `/////x` is a module comment whose text is
  /// `/x`.
  ModuleDoc
}

/// Every comment of `source`, in source order, with offsets counted in
/// `units`: the units glance's offsets count in the source.
///
/// A string starts at a `"` and ends at the next `"` that isn't escaped,
/// and a `\` in it escapes the grapheme after it. A string that never ends
/// ends the scan. A comment's text runs to the next `\n`, less a `\r` just
/// before it; at the end of a source with no `\n`, a final `\r` stays in
/// the text.
pub fn scan(source: String, units: Units) -> List(Found) {
  let scanner =
    Scanner(
      in_code: splitter.new(["//", "\""]),
      in_string: splitter.new(["\"", "\\"]),
      line_end: splitter.new(["\r\n", "\n"]),
      units:,
    )
  loop(scanner, Code, source, 0, [])
}

// What the scan looks for in code, in a string and at the end of a
// comment, and the units it counts in.
type Scanner {
  Scanner(
    in_code: Splitter,
    in_string: Splitter,
    line_end: Splitter,
    units: Units,
  )
}

// Where the rest of the source starts: in code, or inside a string.
type Mode {
  Code
  InString
}

// The comments of `rest`, which starts at `offset` in `mode`, after
// `found`, newest first. It's one function that calls itself, never one of
// two calling each other, since only a call to itself becomes a loop on
// JavaScript, and a source has too many strings and comments for the
// stack.
fn loop(
  scanner: Scanner,
  mode: Mode,
  rest: String,
  offset: Int,
  found: List(Found),
) -> List(Found) {
  let looking_for = case mode {
    Code -> scanner.in_code
    InString -> scanner.in_string
  }
  case mode, splitter.split(looking_for, rest) {
    _, #(_, "", _) -> list.reverse(found)
    Code, #(before, "\"", after) ->
      loop(scanner, InString, after, offset + size(scanner, before) + 1, found)
    Code, #(before, _slashes, after) -> {
      let start = offset + size(scanner, before)
      let #(kind, marker, after) = read_marker(after)
      let #(text, line_end, after) = splitter.split(scanner.line_end, after)
      let comment = Found(kind:, start:, marker:, text:)
      let next = start + marker + size(scanner, text) + size(scanner, line_end)
      loop(scanner, Code, after, next, [comment, ..found])
    }
    InString, #(before, "\"", after) ->
      loop(scanner, Code, after, offset + size(scanner, before) + 1, found)
    InString, #(before, _backslash, after) -> {
      // With nothing after the `\`, the string never ends, which ends the
      // scan.
      let #(escaped, after) =
        string.pop_grapheme(after) |> result.unwrap(#("", ""))
      let next = offset + size(scanner, before) + 1 + size(scanner, escaped)
      loop(scanner, InString, after, next, found)
    }
  }
}

// The kind and marker length of a comment whose first `//` has been read,
// and what follows its marker.
fn read_marker(after: String) -> #(Kind, Int, String) {
  case after {
    "//" <> text -> #(ModuleDoc, 4, text)
    "/" <> text -> #(Doc, 3, text)
    text -> #(Regular, 2, text)
  }
}

fn size(scanner: Scanner, text: String) -> Int {
  line_index.length(text, in: scanner.units)
}
