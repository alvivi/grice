//// Tests for `grice_rules/constant-result-operation`, over its samples and
//// sources the compiler won't let be samples. What it reports depends on
//// the project's target, so its flagged sample is linted once per target.

import birdie
import gleam/list
import gleam/option.{Some}
import grice/diagnostic.{Diagnostic}
import grice/rules
import grice/support
import grice/testing

const code = "grice_rules/constant-result-operation"

// Samples

// On Erlang, every form the rule reads.
pub fn constant_result_operation_flagged_samples_on_erlang_test() {
  let run =
    support.sample("constant_result_operation_flagged")
    |> support.on_target("erlang", [rules.constant_result_operation()])
  testing.expect_codes(run, list.repeat(code, 19))
  testing.render(run)
  |> birdie.snap(title: "built-in constant-result-operation: flagged samples")
}

// On JavaScript, only the Bool forms: a product with 0 isn't constant
// there.
pub fn constant_result_operation_flagged_samples_on_javascript_test() {
  let source = support.sample("constant_result_operation_flagged")
  let found =
    source
    |> support.on_target("javascript", [rules.constant_result_operation()])
    |> testing.diagnostics
    |> list.map(fn(found) {
      let assert Diagnostic(code: found_code, location: Some(location), ..) =
        found
      assert found_code == code
      location.primary.span
    })
  assert found
    == list.map(
      [
        "ready && False", "False && ready", "count > 1 || True",
        "True || check(count)", "check(count) && False", "!True", "!False",
        "{\n    io.println(\"café\")\n    ready\n  }\n  && False",
        "<<0:size(count)>> == <<>> && False", "size *. 2.0 >. 1.0 || True",
        "name <> \"a\" == \"\" && False", "check_name(\"é\") && False",
        "check_name(\"a message whose words cross the margin\") && False",
        "check_name(\"a `quoted` word\") && False",
      ],
      support.span_of(source, _),
    )
}

pub fn constant_result_operation_clean_samples_test() {
  support.sample("constant_result_operation_clean")
  |> support.on_both_targets([rules.constant_result_operation()])
  |> testing.expect_none
}

// The bodies it skips

// An `@external` for Erlang replaces the body on a project whose target is
// Erlang, so the rule skips it there; on JavaScript the body runs, and the
// rule reads it. Skipping every body with an `@external` would miss the
// JavaScript finding.
pub fn constant_result_operation_skips_a_body_an_external_replaces_test() {
  let source =
    "@external(erlang, \"app_ffi\", \"ready\")
pub fn ready(x: Bool) -> Bool {
  x && False
}
"
  source
  |> support.on_target("erlang", [rules.constant_result_operation()])
  |> testing.expect_none
  source
  |> support.on_target("javascript", [rules.constant_result_operation()])
  |> testing.expect_codes([code])
}

// The mirror: an `@external` for JavaScript replaces the body on a project
// whose target is JavaScript, and leaves it to run on Erlang.
pub fn constant_result_operation_skips_a_body_a_javascript_external_replaces_test() {
  let source =
    "@external(javascript, \"./app_ffi.mjs\", \"ready\")
pub fn ready(x: Bool) -> Bool {
  x && False
}
"
  source
  |> support.on_target("erlang", [rules.constant_result_operation()])
  |> testing.expect_codes([code])
  source
  |> support.on_target("javascript", [rules.constant_result_operation()])
  |> testing.expect_none
}

// Guards

// Operations in guards are left alone, the inner one of two nested ones
// included, and one right after the guarded `case`, in the same function,
// is the only finding.
pub fn constant_result_operation_reads_past_a_guard_test() {
  let source =
    "pub fn sized(count: Int, flag: Bool) -> Bool {
  let size = case count {
    _ if count > 1 && False -> 1
    _ if flag && False && False -> 2
    _ -> 3
  }
  size > 1 || True
}
"
  let assert [Diagnostic(code: found, location: Some(location), ..)] =
    source
    |> support.on_both_targets([rules.constant_result_operation()])
    |> testing.diagnostics
  assert found == code
  assert location.primary.span == support.span_of(source, "size > 1 || True")
}

// The hint

// A combining mark right after a backtick in the kept operand still makes
// it one the hint names rather than writes, on every runtime.
pub fn constant_result_operation_names_an_operand_with_a_marked_backtick_test() {
  let assert [Diagnostic(hint: Some(hint), ..)] =
    "pub fn check(text: String) -> Bool {
  text != \"\"
}

pub fn marked() -> Bool {
  check(\"word `\u{0301}word\") && False
}
"
    |> support.on_both_targets([rules.constant_result_operation()])
    |> testing.diagnostics
  assert hint
    == "Write a block in place of the `&&` that keeps the left side once, with `let _ =`, then gives `False`. If the compiler then can't infer a type, annotate it."
}

// A raw carriage return in the kept operand, which would send a terminal
// back to the start of the line, makes it one the hint names too.
pub fn constant_result_operation_names_an_operand_with_a_carriage_return_test() {
  let assert [Diagnostic(hint: Some(hint), ..)] =
    "pub fn check(text: String) -> Bool {
  text != \"\"
}

pub fn returned() -> Bool {
  check(\"a\rb\") && False
}
"
    |> support.on_both_targets([rules.constant_result_operation()])
    |> testing.diagnostics
  assert hint
    == "Write a block in place of the `&&` that keeps the left side once, with `let _ =`, then gives `False`. If the compiler then can't infer a type, annotate it."
}
