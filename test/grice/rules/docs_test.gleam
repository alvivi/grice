//// Tests that keep the rule reference, the samples and the changelog in
//// step with the catalogue of built-in rules: each built-in links to its
//// section of docs/RULES.md, which has its heading and its table row in
//// the catalogue's order, has both samples, and was added in the release
//// of its first changelog mention. The files are read from the repository
//// root, as the samples are.

import gleam/list
import gleam/result
import gleam/string
import grice/rule
import grice/rules.{type Added, type Builtin, type BuiltinSet}
import grice/support
import simplifile

// The catalogue
//
// Each built-in marked as one, with its section as its URL. That each has
// a code of its own follows from its heading occurring once (below).

pub fn each_built_in_links_to_its_section_and_is_marked_test() {
  let built_ins = rules.builtins()
  assert list.map(built_ins, fn(entry) { rule.url(entry.rule) })
    == list.map(built_ins, fn(entry) { support.built_in_url(code(entry)) })
  assert list.all(built_ins, fn(entry) {
    rule.origin(entry.rule) == rule.BuiltIn
  })
}

// The rule reference
//
// The headings and the tables of docs/RULES.md, compared as ordered lists,
// so a heading or a row missing, repeated, out of place or left over fails.

// The `## <name>` headings after "## The rules" are the built-ins', in
// order, and each occurs once in the whole document, since GitHub gives its
// anchor to the first heading with its text.
pub fn each_built_in_has_its_section_in_order_test() {
  let lines = read_lines("docs/RULES.md")
  let headings =
    lines
    |> list.drop_while(fn(line) { line != "## The rules" })
    |> list.drop(1)
    |> list.filter_map(fn(line) {
      case line {
        "## " <> heading -> Ok(heading)
        _ -> Error(Nil)
      }
    })
  let names = list.map(rules.builtins(), name)
  assert headings == names
  assert list.filter(names, fn(name) {
      list.count(lines, fn(line) { line == "## " <> name }) != 1
    })
    == []
}

// Each set's table is its built-ins' rows, in order, with the catalogue's
// summary word for word.
pub fn each_set_has_its_table_rows_in_order_test() {
  let lines = read_lines("docs/RULES.md")
  let tables = [
    #("### The default set", rules.DefaultSet),
    #("### The simplify pack", rules.SimplifyPack),
    #("### The library pack", rules.LibraryPack),
    #("### The preview pack", rules.PreviewPack),
  ]
  assert list.map(tables, fn(table) { table_rows(lines, under: table.0) })
    == list.map(tables, fn(table) { expected_rows(table.1) })
}

// The rows after the `|---|---|` line under `heading`, before the next
// heading, up to the first line that isn't a row.
fn table_rows(lines: List(String), under heading: String) -> List(String) {
  lines
  |> list.drop_while(fn(line) { line != heading })
  |> list.drop(1)
  |> list.take_while(fn(line) { !string.starts_with(line, "#") })
  |> list.drop_while(fn(line) { line != "|---|---|" })
  |> list.drop(1)
  |> list.take_while(fn(line) { string.starts_with(line, "|") })
}

fn expected_rows(set: BuiltinSet) -> List(String) {
  rules.builtins()
  |> list.filter(fn(entry) { entry.set == set })
  |> list.map(fn(entry) {
    "| [`"
    <> code(entry)
    <> "`](#"
    <> name(entry)
    <> ") | "
    <> entry.summary
    <> " |"
  })
}

// Samples
//
// Each built-in's flagged and clean samples, named after it with its
// hyphens as underscores.

pub fn each_built_in_has_both_samples_test() {
  let missing =
    rules.builtins()
    |> list.flat_map(fn(entry) {
      let sample =
        "test/grice/rules/samples/" <> string.replace(name(entry), "-", "_")
      [sample <> "_flagged.gleam", sample <> "_clean.gleam"]
    })
    |> list.filter(fn(path) { simplifile.is_file(path) != Ok(True) })
  assert missing == []
}

// The changelog
//
// A built-in was added in the earliest release whose section of
// CHANGELOG.md names its code in backticks, or is unreleased while only the
// Unreleased section names it. A section runs from its `## [` heading to
// the next, newest first.

pub fn each_built_in_was_added_in_its_first_changelog_mention_test() {
  let sections = changelog_sections(read_lines("CHANGELOG.md"))
  let built_ins = rules.builtins()
  assert list.map(built_ins, fn(entry) {
      #(code(entry), first_mention(sections, code(entry)))
    })
    == list.map(built_ins, fn(entry) { #(code(entry), Ok(entry.added)) })
}

// Each section as the release its heading names and its lines, in the
// order of the changelog.
fn changelog_sections(lines: List(String)) -> List(#(Added, List(String))) {
  lines
  |> list.fold([], fn(sections, line) {
    case release(line), sections {
      Ok(release), _ -> [#(release, []), ..sections]
      Error(Nil), [#(release, section), ..rest] -> [
        #(release, [line, ..section]),
        ..rest
      ]
      Error(Nil), [] -> []
    }
  })
  |> list.reverse
}

// The release a line heads the section of, when it starts with `## [`:
// `Unreleased`, or the version before the closing bracket. A heading
// without that bracket fails the test, since its section would join the
// release above it.
fn release(line: String) -> Result(Added, Nil) {
  case line {
    "## [Unreleased]" <> _ -> Ok(rules.Unreleased)
    "## [" <> heading -> {
      let assert Ok(#(version, _)) = string.split_once(heading, "]")
        as { "the changelog heading " <> line <> " has no closing bracket" }
      Ok(rules.AddedIn(version))
    }
    _ -> Error(Nil)
  }
}

// The release of the last section, the oldest, that names `code`.
fn first_mention(
  sections: List(#(Added, List(String))),
  code: String,
) -> Result(Added, Nil) {
  sections
  |> list.filter(fn(section) {
    list.any(section.1, string.contains(_, "`" <> code <> "`"))
  })
  |> list.last
  |> result.map(fn(section) { section.0 })
}

// Helpers

fn code(entry: Builtin) -> String {
  rule.code(entry.rule)
}

// The built-in's name: its code without `grice_rules/`, which is also its
// heading and anchor in docs/RULES.md.
fn name(entry: Builtin) -> String {
  let assert "grice_rules/" <> name = code(entry)
    as { code(entry) <> " isn't a built-in's code" }
  name
}

fn read_lines(path: String) -> List(String) {
  let assert Ok(text) = simplifile.read(path) as { "can't read " <> path }
  string.split(text, "\n")
}
