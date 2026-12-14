//// Tests for `grice_rules/duplicate-guard-clause`, over its samples and
//// sources the compiler won't let be samples: the forms it reports as
//// unreachable, where the rule stays silent.

import birdie
import gleam/list
import gleam/option.{Some}
import grice/diagnostic.{Diagnostic}
import grice/rules
import grice/support
import grice/testing

const code = "grice_rules/duplicate-guard-clause"

// Samples

pub fn duplicate_guard_clause_flagged_samples_test() {
  let run =
    support.sample("duplicate_guard_clause_flagged")
    |> support.on_both_targets([rules.duplicate_guard_clause()])
  testing.expect_codes(run, list.repeat(code, 12))
  testing.render(run)
  |> birdie.snap(title: "built-in duplicate-guard-clause: flagged samples")
}

pub fn duplicate_guard_clause_clean_samples_test() {
  support.sample("duplicate_guard_clause_clean")
  |> support.on_both_targets([rules.duplicate_guard_clause()])
  |> testing.expect_none
}

// The labels and the line

// The primary label runs from the repeat's first pattern to the end of its
// guard, the secondary covers the earlier clause the same way, and the
// hint names the earlier clause's line, counted in glance's units on each
// runtime past text outside ASCII.
pub fn duplicate_guard_clause_labels_both_clauses_test() {
  let source =
    "pub fn sized(n: Int, limit: Int) -> String {
  case n {
    m if m > limit -> \"café\"
    0 -> \"zéro\"
    k if k > limit -> \"énorme\"
    _ -> \"petit\"
  }
}
"
  let assert [Diagnostic(code: found, location: Some(location), hint:, ..)] =
    source
    |> support.on_both_targets([rules.duplicate_guard_clause()])
    |> testing.diagnostics
  assert found == code
  assert location.primary.span == support.span_of(source, "k if k > limit")
  assert list.map(location.secondary, fn(label) { label.span })
    == [support.span_of(source, "m if m > limit")]
  assert hint
    == Some(
      "Remove this clause: the clause on line 3 has the same patterns and guard, and comes first. If the compiler then can't infer a type, annotate it.",
    )
}

// The bodies it skips

// An `@external` for Erlang replaces the body on a project whose target is
// Erlang, so the rule skips it there; on JavaScript the body runs, and the
// rule reads it.
pub fn duplicate_guard_clause_skips_a_body_an_external_replaces_test() {
  let source =
    "@external(erlang, \"app_ffi\", \"sized\")
pub fn sized(n: Int, limit: Int) -> Int {
  case n {
    m if m > limit -> 1
    k if k > limit -> 2
    _ -> 3
  }
}
"
  source
  |> support.on_target("erlang", [rules.duplicate_guard_clause()])
  |> testing.expect_none
  source
  |> support.on_target("javascript", [rules.duplicate_guard_clause()])
  |> testing.expect_codes([code])
}

// The mirror: an `@external` for JavaScript replaces the body on a project
// whose target is JavaScript, and leaves it to run on Erlang.
pub fn duplicate_guard_clause_skips_a_body_a_javascript_external_replaces_test() {
  let source =
    "@external(javascript, \"./app_ffi.mjs\", \"sized\")
pub fn sized(n: Int, limit: Int) -> Int {
  case n {
    m if m > limit -> 1
    k if k > limit -> 2
    _ -> 3
  }
}
"
  source
  |> support.on_target("erlang", [rules.duplicate_guard_clause()])
  |> testing.expect_codes([code])
  source
  |> support.on_target("javascript", [rules.duplicate_guard_clause()])
  |> testing.expect_none
}

// What the compiler reports
//
// Each function below has a clause the compiler reports as unreachable, or
// a subject it reports as a literal or a value it builds only to match,
// where a guarded clause repeats an earlier one. The rule is silent at
// each.

// The compiler knows the variant of each subject, written as a value,
// bound to one, given by a block whose statements bind or narrow it, or
// narrowed by a `case`, `let assert` or `as`, and reports both guarded
// clauses, or the subject.
pub fn duplicate_guard_clause_is_silent_where_the_compiler_knows_the_subject_test() {
  support.known_subjects(fn(_matched, missed) {
    missed <> " if g -> 1\n" <> missed <> " if g -> 2\n_ -> 3"
  })
  |> support.beside_variants([rules.duplicate_guard_clause()])
  |> testing.expect_none
}

// An unguarded clause between the two matches what the repeat does, by
// value, by an imported alias of the constructor, or by the same text, and
// the compiler reports the repeat; an impossible bit-array segment is
// reported with no earlier clause.
pub fn duplicate_guard_clause_is_silent_past_a_clause_that_covers_the_repeat_test() {
  "import variants.{type T, A, A as AliasA}

pub fn covered(r: T, n: Int) -> Int {
  case r {
    A(k) if k > n -> 1
    A(_) -> 2
    A(m) if m > n -> 3
    _ -> 4
  }
}

pub fn aliased(x: T, n: Int) -> Int {
  case x {
    A(k) if k > n -> 1
    AliasA(_) -> 2
    A(m) if m > n -> 3
    _ -> 4
  }
}

pub fn spelled(x: Int, n: Int) -> Int {
  case x {
    0x1 if n > 0 -> 1
    1 -> 2
    0x1 if n > 0 -> 3
    _ -> 4
  }
}

pub fn same_text(s: String, g: Bool) -> Int {
  case s {
    \"\\\\\" -> 1
    \"\\\\\" if g -> 2
    \"\\\\\" if g -> 3
    _ -> 4
  }
}

pub fn impossible(b: BitArray, n: Int) -> Int {
  case b {
    <<256>> if n > 0 -> 1
    <<256>> if n > 0 -> 2
    _ -> 3
  }
}
"
  |> support.beside_variants([rules.duplicate_guard_clause()])
  |> testing.expect_none
}

// A constructor written with its module, and labelled arguments in
// another order, cover the repeat, and the compiler reports it.
pub fn duplicate_guard_clause_is_silent_past_other_spellings_test() {
  "import variants.{type Named, type T, A, Named}

pub fn qualified(x: T, n: Int) -> Int {
  case x {
    A(k) if k > n -> 1
    variants.A(_) -> 2
    A(m) if m > n -> 3
    _ -> 4
  }
}

pub fn labels(value: Named, n: Int) -> Int {
  case value {
    Named(a: 0, b: 1) if n > 0 -> 1
    Named(b: 1, a: 0) -> 2
    Named(a: 0, b: 1) if n > 0 -> 3
    Named(..) -> 4
  }
}
"
  |> support.beside_variants([rules.duplicate_guard_clause()])
  |> testing.expect_none
}

// The compiler compares `0.0` and `-0.0` equal, and finds one after the
// other unreachable in some builds and not in others, by how it hashes
// them, so these can't be samples: the rule counts the two zeros as one
// value, on both targets, and leaves the repeats alone. `1.0` and `-1.0`
// stay apart, so the repeat of `-1.0` is reported.
pub fn duplicate_guard_clause_is_silent_past_a_zero_of_the_other_sign_test() {
  "pub fn pick(x: Float, keep: Bool) -> Int {
  case x {
    0.0 -> 1
    -0.0 if keep -> 1
    -0.0 if keep -> 1
    _ -> 1
  }
}

pub fn flipped(x: Float, keep: Bool) -> Int {
  case x {
    -0.0 -> 1
    0.0 if keep -> 1
    0.0 if keep -> 1
    _ -> 1
  }
}
"
  |> support.on_both_targets([rules.duplicate_guard_clause()])
  |> testing.expect_none
  "pub fn signs(x: Float, keep: Bool) -> Int {
  case x {
    1.0 -> 1
    -1.0 if keep -> 1
    -1.0 if keep -> 1
    _ -> 1
  }
}
"
  |> support.on_both_targets([rules.duplicate_guard_clause()])
  |> testing.expect_codes([code])
}

// The compiler reads `0`, `-0` and `-0x0` as one value and reports a
// clause after an earlier one of them, so these can't be samples. The rule
// reads them as one too, on both runtimes, and leaves the repeats alone:
// on JavaScript a negative zero hashes apart from `0`, so, past an earlier
// `2`, a lookup among the earlier literals can miss it.
pub fn duplicate_guard_clause_is_silent_past_an_int_zero_of_the_other_sign_test() {
  "pub fn pick(x: Int, keep: Bool) -> Int {
  case x {
    2 -> 1
    0 -> 1
    -0 if keep -> 1
    -0 if keep -> 1
    _ -> 1
  }
}

pub fn hexadecimal(x: Int, keep: Bool) -> Int {
  case x {
    2 -> 1
    -0x0 -> 1
    0 if keep -> 1
    0 if keep -> 1
    _ -> 1
  }
}
"
  |> support.on_both_targets([rules.duplicate_guard_clause()])
  |> testing.expect_none
}

// Where the compiler is silent

// An alternative that an earlier one of its own clause covers might be
// unreachable, so the rule leaves its clause alone, though with a guard
// the compiler doesn't report it: a finding missed, never one the
// compiler gives.
pub fn duplicate_guard_clause_leaves_alone_a_clause_with_a_repeated_alternative_test() {
  "pub fn own_alternative(x: Int, n: Int) -> Int {
  case x {
    0 if n > 0 -> 1
    1 | 0x1 if n > 0 -> 2
    1 | 0x1 if n > 0 -> 3
    _ -> 4
  }
}
"
  |> support.on_both_targets([rules.duplicate_guard_clause()])
  |> testing.expect_none
}

// A shorthand size of `0` and one of `-0` are the same size, so the second
// guard repeats the first, on both runtimes, though glance reads `-0` there
// as an Int that is a negative zero on JavaScript, equal to `0` but hashed
// apart from it. Gleam 1.15.4 turns `n:-0` into Erlang that doesn't
// compile, so this can't be a sample.
pub fn duplicate_guard_clause_reports_a_repeat_whose_size_is_a_zero_of_the_other_sign_test() {
  "pub fn pick(x: Int, n: Int, bits: BitArray) -> Int {
  case x {
    0 if bits == <<n:0>> -> 1
    0 if bits == <<n:-0>> -> 2
    _ -> 3
  }
}
"
  |> support.on_both_targets([rules.duplicate_guard_clause()])
  |> testing.expect_codes([code])
}
