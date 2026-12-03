//// Tests for `grice_rules/self-assigned-field`, over its samples and
//// sources the compiler won't let be samples.

import birdie
import gleam/list
import gleam/option.{Some}
import gleam/string
import grice/diagnostic.{Diagnostic}
import grice/rules
import grice/support
import grice/testing

const code = "grice_rules/self-assigned-field"

// Samples

pub fn self_assigned_field_flagged_samples_test() {
  let run =
    support.sample("self_assigned_field_flagged")
    |> support.on_both_targets([rules.self_assigned_field()])
  testing.expect_codes(run, list.repeat(code, 5))
  testing.render(run)
  |> birdie.snap(title: "built-in self-assigned-field: flagged samples")
}

pub fn self_assigned_field_clean_samples_test() {
  support.sample("self_assigned_field_clean")
  |> support.on_both_targets([rules.self_assigned_field()])
  |> testing.expect_none
}

// Forms the compiler warns on

// An update that gives every field is the compiler's "Redundant record
// update", so a sample can't hold it, and the rule leaves it alone.
pub fn self_assigned_field_leaves_an_update_of_every_field_alone_test() {
  "pub type Cursor {
  Cursor(line: Int, column: Int)
}

pub fn same(cursor: Cursor) -> Cursor {
  Cursor(..cursor, line: cursor.line, column: 1)
}
"
  |> support.on_both_targets([rules.self_assigned_field()])
  |> testing.expect_none
}

// The label

// The label covers the field from its label to its value, found in the
// source, where text before it counts other units on each target.
pub fn self_assigned_field_labels_the_field_test() {
  let source =
    "pub type Cursor {
  Cursor(file: String, line: Int, column: Int)
}

pub fn renamed(cursor: Cursor) -> Cursor {
  Cursor(..cursor, file: \"café\", line:
    cursor.line)
}
"
  let assert [Diagnostic(code: found, location: Some(location), ..)] =
    source
    |> support.on_both_targets([rules.self_assigned_field()])
    |> testing.diagnostics
  assert found == code
  assert location.primary.span
    == support.span_of(source, "line:\n    cursor.line")
}

// With a comment between the label and the value, the label still starts
// at the field's label, not at the label and colon the comment holds.
pub fn self_assigned_field_labels_the_field_across_a_comment_test() {
  use #(source, comment) <- list.each(commented())
  let assert [Diagnostic(location: Some(location), ..)] =
    source
    |> support.on_both_targets([rules.self_assigned_field()])
    |> testing.diagnostics
  assert location.primary.span
    == support.span_of(source, "line:\n    " <> comment <> "\n    cursor.line")
}

// A suppression above the field's label hides the finding, and is used.
pub fn self_assigned_field_is_hidden_above_its_label_test() {
  use #(source, _comment) <- list.each(commented())
  string.replace(
    source,
    "file: \"x\", line:",
    "file: \"x\",\n    // grice-ignore grice_rules/self-assigned-field: Kept for the test.\n    line:",
  )
  |> support.on_both_targets([rules.self_assigned_field()])
  |> testing.expect_none
}

// An update whose self-assigned field has a comment between its label and
// its value, which ends as a field would, `, line:`, with the comment: as
// written, and with U+0301 after its `//`, which makes a grapheme of the
// second slash and the mark.
fn commented() -> List(#(String, String)) {
  use comment <- list.map([
    "// Example text, line:",
    "//\u{0301} Example text, line:",
  ])
  let source = "pub type Cursor {
  Cursor(file: String, line: Int, column: Int)
}

pub fn renamed(cursor: Cursor) -> Cursor {
  Cursor(..cursor, file: \"x\", line:
    " <> comment <> "
    cursor.line)
}
"
  #(source, comment)
}

// The bodies it skips

// An `@external` for Erlang replaces the body on a project whose target is
// Erlang, so the rule skips it there; on JavaScript the body runs, and the
// rule reads it.
pub fn self_assigned_field_skips_a_body_an_external_replaces_test() {
  let source =
    "pub type Cursor {
  Cursor(file: String, line: Int, column: Int)
}

@external(erlang, \"app_ffi\", \"copy\")
pub fn copy(cursor: Cursor) -> Cursor {
  Cursor(..cursor, line: cursor.line)
}
"
  source
  |> support.on_target("erlang", [rules.self_assigned_field()])
  |> testing.expect_none
  source
  |> support.on_target("javascript", [rules.self_assigned_field()])
  |> testing.expect_codes([code])
}

// The mirror: an `@external` for JavaScript replaces the body on a project
// whose target is JavaScript, and leaves it to run on Erlang.
pub fn self_assigned_field_skips_a_body_a_javascript_external_replaces_test() {
  let source =
    "pub type Cursor {
  Cursor(file: String, line: Int, column: Int)
}

@external(javascript, \"./app_ffi.mjs\", \"copy\")
pub fn copy(cursor: Cursor) -> Cursor {
  Cursor(..cursor, line: cursor.line)
}
"
  source
  |> support.on_target("erlang", [rules.self_assigned_field()])
  |> testing.expect_codes([code])
  source
  |> support.on_target("javascript", [rules.self_assigned_field()])
  |> testing.expect_none
}
