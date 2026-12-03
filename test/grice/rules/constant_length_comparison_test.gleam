//// Tests for `grice_rules/constant-length-comparison`, over its samples
//// and sources the compiler won't let be samples.

import birdie
import gleam/list
import grice/rules
import grice/support
import grice/testing

const code = "grice_rules/constant-length-comparison"

// Samples

pub fn constant_length_comparison_flagged_samples_test() {
  let run =
    support.sample("constant_length_comparison_flagged")
    |> support.on_both_targets([rules.constant_length_comparison()])
  testing.expect_codes(run, list.repeat(code, 13))
  testing.render(run)
  |> birdie.snap(title: "built-in constant-length-comparison: flagged samples")
}

pub fn constant_length_comparison_clean_samples_test() {
  support.sample("constant_length_comparison_clean")
  |> support.on_both_targets([rules.constant_length_comparison()])
  |> testing.expect_none
}

// Forms the compiler warns on

// The compiler warns that the capture is redundant, so a sample can't hold
// this. The call reader reads it as the length, and the comparison is
// still always True.
pub fn constant_length_comparison_reports_a_redundant_capture_test() {
  "import gleam/list

pub fn piped(items: List(Int)) -> Bool {
  items |> list.length(_) >= 0
}
"
  |> support.on_both_targets([rules.constant_length_comparison()])
  |> testing.expect_codes([code])
}

// The bodies it skips

// An `@external` for Erlang replaces the body on a project whose target is
// Erlang, so the rule skips it there; on JavaScript the body runs, and the
// rule reads it.
pub fn constant_length_comparison_skips_a_body_an_external_replaces_test() {
  let source =
    "import gleam/list

@external(erlang, \"app_ffi\", \"checked\")
pub fn checked(items: List(Int)) -> Bool {
  list.length(items) >= 0
}
"
  source
  |> support.on_target("erlang", [rules.constant_length_comparison()])
  |> testing.expect_none
  source
  |> support.on_target("javascript", [rules.constant_length_comparison()])
  |> testing.expect_codes([code])
}

// The mirror: an `@external` for JavaScript replaces the body on a project
// whose target is JavaScript, and leaves it to run on Erlang.
pub fn constant_length_comparison_skips_a_body_a_javascript_external_replaces_test() {
  let source =
    "import gleam/list

@external(javascript, \"./app_ffi.mjs\", \"checked\")
pub fn checked(items: List(Int)) -> Bool {
  list.length(items) >= 0
}
"
  source
  |> support.on_target("erlang", [rules.constant_length_comparison()])
  |> testing.expect_codes([code])
  source
  |> support.on_target("javascript", [rules.constant_length_comparison()])
  |> testing.expect_none
}

// Gaps

// girard can't type `broken`, so the rule has no answer there and stays
// silent, and the run has only the note on the gap.
pub fn constant_length_comparison_is_silent_over_a_gap_test() {
  "import gleam/list

pub fn broken(items: List(Int)) -> Bool {
  let _ = 1 + \"one\"
  list.length(items) >= 0
}
"
  |> support.on_both_targets([rules.constant_length_comparison()])
  |> testing.expect_codes(["grice/untyped-definition"])
}
