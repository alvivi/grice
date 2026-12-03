//// Tests for `grice_rules/random-always-zero`, over its samples and
//// sources the compiler won't let be samples.

import birdie
import gleam/list
import grice/rules
import grice/support
import grice/testing

const code = "grice_rules/random-always-zero"

// Samples

pub fn random_always_zero_flagged_samples_test() {
  let run =
    support.sample("random_always_zero_flagged")
    |> support.on_both_targets([rules.random_always_zero()])
  testing.expect_codes(run, list.repeat(code, 7))
  testing.render(run)
  |> birdie.snap(title: "built-in random-always-zero: flagged samples")
}

pub fn random_always_zero_clean_samples_test() {
  support.sample("random_always_zero_clean")
  |> support.on_both_targets([rules.random_always_zero()])
  |> testing.expect_none
}

// Forms the compiler warns on

// The compiler warns that each capture is redundant, so a sample can't
// hold these. The call reader reads each as the call, and each number is
// still always 0.
pub fn random_always_zero_reports_redundant_captures_test() {
  "import gleam/float
import gleam/int

pub fn piped_bound() -> Int {
  1 |> int.random(_)
}

pub fn piped_truncation() -> Int {
  float.random() |> float.truncate(_)
}
"
  |> support.on_both_targets([rules.random_always_zero()])
  |> testing.expect_codes([code, code])
}

// The bodies it skips

// An `@external` for Erlang replaces the body on a project whose target is
// Erlang, so the rule skips it there; on JavaScript the body runs, and the
// rule reads it.
pub fn random_always_zero_skips_a_body_an_external_replaces_test() {
  let source =
    "import gleam/int

@external(erlang, \"app_ffi\", \"roll\")
pub fn roll() -> Int {
  int.random(1)
}
"
  source
  |> support.on_target("erlang", [rules.random_always_zero()])
  |> testing.expect_none
  source
  |> support.on_target("javascript", [rules.random_always_zero()])
  |> testing.expect_codes([code])
}

// The mirror: an `@external` for JavaScript replaces the body on a project
// whose target is JavaScript, and leaves it to run on Erlang.
pub fn random_always_zero_skips_a_body_a_javascript_external_replaces_test() {
  let source =
    "import gleam/int

@external(javascript, \"./app_ffi.mjs\", \"roll\")
pub fn roll() -> Int {
  int.random(1)
}
"
  source
  |> support.on_target("erlang", [rules.random_always_zero()])
  |> testing.expect_codes([code])
  source
  |> support.on_target("javascript", [rules.random_always_zero()])
  |> testing.expect_none
}

// Gaps

// girard can't type `broken`, so the rule has no answer there and stays
// silent, and the run has only the note on the gap.
pub fn random_always_zero_is_silent_over_a_gap_test() {
  "import gleam/int

pub fn broken() -> Int {
  let _ = 1 + \"one\"
  int.random(1)
}
"
  |> support.on_both_targets([rules.random_always_zero()])
  |> testing.expect_codes(["grice/untyped-definition"])
}
