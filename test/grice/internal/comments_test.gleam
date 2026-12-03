//// Tests for the comment scanner: a few answers shown directly, then a
//// differential test that it finds what glexer, the lexer glance uses,
//// finds, read the way grice read comments with glexer before it had the
//// scanner. It runs over hand-written sources of the cases that are easy
//// to get wrong and over every Gleam source at hand: grice's own and those
//// of the packages installed under `build/packages/`, which every build
//// has.

import gleam/dict
import gleam/list
import gleam/pair
import gleam/string
import glexer
import glexer/token
import grice/internal/comments.{Doc, Found, ModuleDoc, Regular}
import grice/internal/line_index.{Bytes, CodeUnits}
import grice/internal/loader
import simplifile

// What the scanner finds

pub fn scan_reads_a_comment_on_a_crlf_line_without_its_line_ending_test() {
  assert comments.scan("a // note\r\nb", Bytes)
    == [Found(Regular, 2, 2, " note")]
}

pub fn scan_reads_each_kind_of_comment_test() {
  assert comments.scan("// a\n/// b\n//// c\n///// d", Bytes)
    == [
      Found(Regular, 0, 2, " a"),
      Found(Doc, 5, 3, " b"),
      Found(ModuleDoc, 11, 4, " c"),
      Found(ModuleDoc, 18, 4, "/ d"),
    ]
}

pub fn scan_skips_slashes_inside_a_string_test() {
  assert comments.scan("\"// not\" /// doc", Bytes)
    == [Found(Doc, 9, 3, " doc")]
}

pub fn scan_stops_at_a_string_that_never_ends_test() {
  assert comments.scan("// one\n\"// two", Bytes)
    == [Found(Regular, 0, 2, " one")]
}

pub fn scan_counts_offsets_in_the_units_it_is_given_test() {
  let source = "\"é😀\" // x"
  assert comments.scan(source, Bytes) == [Found(Regular, 9, 2, " x")]
  assert comments.scan(source, CodeUnits) == [Found(Regular, 6, 2, " x")]
}

// The same comments as glexer

pub fn scan_finds_what_glexer_finds_in_handwritten_sources_test() {
  assert list.filter(handwritten, differs) == []
}

pub fn scan_finds_what_glexer_finds_in_every_gleam_source_test() {
  let sources = gleam_sources()
  // Both kinds of source are there, so the test can't pass on none.
  let names = list.map(sources, pair.first)
  assert list.contains(names, "test/grice/internal/comments_test.gleam")
  assert list.contains(names, "glexer")
  let differing =
    list.filter(sources, fn(entry) { differs(entry.1) })
    |> list.map(pair.first)
  assert differing == []
}

// Sources of the cases that are easy to get wrong: line endings, the
// kinds of comment, strings with escapes or no end, and characters outside
// ASCII before a comment, whose offsets differ between bytes and UTF-16
// code units.
const handwritten = [
  "", "// end", "x //", "a // x\r\nb", "//\r\n", "a\r//cr only\r\nb",
  "// a final carriage return\r", "// two carriage returns\r\r\n",
  "x /// doc\r\n//// mod\n", "/////five", "//////six\n///\n////\n",
  "\"//\" // y", "\"\\\"//\" // z", "\"\\\\\" // an escaped backslash", "\"abc",
  "\"abc // in a string that never ends", "\"\\", "\"\\é\" // after",
  "\"\\e\u{301}\" // a combining mark after a letter",
  "\"\\\u{301}\" // an escaped combining mark", "\"\\\r\n\" // an escaped crlf",
  "\"\\\n\" // an escaped newline", "\"\\😀\" // emoji",
  "\"\\\u{0600}\" // q\" // r", "\u{FEFF}// after a byte order mark",
  "\u{FEFF}pub fn a() { \"é\" } // after a byte order mark and a string",
  "const a = \"日本語\" // wide\nconst b = \"😀😀\" /// wider\n",
  "// é\n// 😀 still\n",
]

// Whether the scanner and glexer find different comments in `source`,
// counted in glance's units, as facts counts them.
fn differs(source: String) -> Bool {
  comments.scan(source, line_index.tree_units()) != glexer_comments(source)
}

// The comments glexer finds, read as grice read them before the scanner:
// each comment token, with glexer's offset, which counts glance's units,
// its marker's length and its text.
fn glexer_comments(source: String) -> List(comments.Found) {
  use #(token, glexer.Position(byte_offset: start)) <- list.filter_map(
    glexer.new(source)
    |> glexer.discard_whitespace
    |> glexer.lex,
  )
  case token {
    token.CommentNormal(text) -> Ok(Found(Regular, start, 2, text))
    token.CommentDoc(text) -> Ok(Found(Doc, start, 3, text))
    token.CommentModule(text) -> Ok(Found(ModuleDoc, start, 4, text))
    _ -> Error(Nil)
  }
}

// Every `.gleam` file under grice's `src/` and `test/`, by path, and every
// module of the installed packages, by name, each read as grice reads a
// source, every byte kept.
fn gleam_sources() -> List(#(String, String)) {
  let assert Ok(loader.Installed(sources: installed, ..)) =
    loader.installed(".")
    as "the installed packages"
  list.flat_map(["src", "test"], fn(directory) {
    let assert Ok(files) = simplifile.get_files(directory) as directory
    list.filter(files, string.ends_with(_, ".gleam"))
  })
  |> list.map(fn(path) {
    let assert Ok(bytes) = simplifile.read_bits(path) as path
    let assert Ok(source) = line_index.decode(bytes) as path
    #(path, source)
  })
  |> list.append(dict.to_list(installed))
}
