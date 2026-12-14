//// Tests for `grice_rules/all-clauses-identical`, over its samples and
//// sources the compiler won't let be samples: the forms it reports as an
//// unreachable pattern or a match on a literal, where the rule stays
//// silent.

import birdie
import gleam/list
import gleam/option.{Some}
import grice/diagnostic.{Diagnostic}
import grice/rules
import grice/rules/samples/all_clauses_identical_clean as clean
import grice/rules/samples/all_clauses_identical_flagged as flagged
import grice/support
import grice/testing

const code = "grice_rules/all-clauses-identical"

// Samples

pub fn all_clauses_identical_flagged_samples_test() {
  let run =
    support.sample("all_clauses_identical_flagged")
    |> support.on_both_targets([rules.all_clauses_identical()])
  testing.expect_codes(run, list.repeat(code, 25))
  testing.render(run)
  |> birdie.snap(title: "built-in all-clauses-identical: flagged samples")
}

pub fn all_clauses_identical_clean_samples_test() {
  support.sample("all_clauses_identical_clean")
  |> support.on_both_targets([rules.all_clauses_identical()])
  |> testing.expect_none
}

// The hint

// The kept subject is written byte for byte, past text outside ASCII and
// with some in it, on each runtime.
pub fn all_clauses_identical_keeps_a_subject_outside_ascii_test() {
  let assert [Diagnostic(hint: Some(hint), ..)] =
    "fn load(path: String) -> Result(String, Nil) {
  Ok(path)
}

pub fn touch(name: String) -> Nil {
  let _ = \"café\"
  case load(\"é/\" <> name) {
    Ok(_) -> Nil
    Error(_) -> Nil
  }
}
"
    |> support.on_both_targets([rules.all_clauses_identical()])
    |> testing.diagnostics
  assert hint
    == "Write `{ let _ = load(\"é/\" <> name) Nil }` in place of the case, so its subject still runs. If the compiler then can't infer a type, annotate it."
}

// A combining mark right after a backtick in the kept subject still makes
// it one the hint names rather than writes, on every runtime.
pub fn all_clauses_identical_names_a_subject_with_a_marked_backtick_test() {
  let assert [Diagnostic(hint: Some(hint), ..)] =
    "fn load(path: String) -> Result(String, Nil) {
  Ok(path)
}

pub fn touch() -> Nil {
  case load(\"word `\u{0301}word\") {
    Ok(_) -> Nil
    Error(_) -> Nil
  }
}
"
    |> support.on_both_targets([rules.all_clauses_identical()])
    |> testing.diagnostics
  assert hint
    == "Write a block in place of the case that keeps its subject once, with `let _ =`, then gives the body its clauses share. If the compiler then can't infer a type, annotate it."
}

// A raw carriage return in the kept subject, which would send a terminal
// back to the start of the line, makes it one the hint names too.
pub fn all_clauses_identical_names_a_subject_with_a_carriage_return_test() {
  let assert [Diagnostic(hint: Some(hint), ..)] =
    "fn load(path: String) -> Result(String, Nil) {
  Ok(path)
}

pub fn touch() -> Nil {
  case load(\"a\rb\") {
    Ok(_) -> Nil
    Error(_) -> Nil
  }
}
"
    |> support.on_both_targets([rules.all_clauses_identical()])
    |> testing.diagnostics
  assert hint
    == "Write a block in place of the case that keeps its subject once, with `let _ =`, then gives the body its clauses share. If the compiler then can't infer a type, annotate it."
}

// A body that starts with `-` is written in a block of its own: after the
// kept subject, `-n` would be read as a subtraction from it.
pub fn all_clauses_identical_keeps_a_negated_body_apart_test() {
  let assert [Diagnostic(hint: Some(hint), ..)] =
    "fn load(path: String) -> Result(String, Nil) {
  Ok(path)
}

pub fn negated(path: String, n: Int) -> Int {
  case load(path) {
    Ok(_) -> -n
    Error(_) -> -n
  }
}
"
    |> support.on_both_targets([rules.all_clauses_identical()])
    |> testing.diagnostics
  assert hint
    == "Write `{ let _ = load(path) { -n } }` in place of the case, so its subject still runs. If the compiler then can't infer a type, annotate it."
}

// The edit applied, in the clean sample, gives what the `case` in the
// flagged sample gives.
pub fn all_clauses_identical_negated_body_edit_gives_the_same_value_test() {
  assert flagged.negated("path", 2) == -2
  assert clean.negated("path", 2) == -2
}

// A body that is an operator, a pipe included, or starts with `-` gets a
// block of its own, wherever the `case` is: in its place, `2 * 1 + 2`
// would group as `(2 * 1) + 2`, `-n` after `value()` would subtract from
// it, `f |> identity(1, _)` would capture `identity`, and an operator
// wouldn't parse as a bit-array segment or would group otherwise after
// `panic as`. A `let` needs no block, but gets one too.
pub fn all_clauses_identical_puts_an_operator_body_in_a_block_test() {
  let hints =
    "fn identity(value: a) -> a {
  value
}

pub fn grouped(flag: Bool) -> Int {
  2 * case flag {
    True -> 1 + 2
    False -> 1 + 2
  }
}

pub fn joined(flag: Bool, value: fn() -> Int, n: Int) -> Int {
  value()
  case flag {
    True -> -n
    False -> -n
  }
}

pub fn literal(flag: Bool) -> Int {
  case flag {
    True -> -1
    False -> -1
  }
}

pub fn captured(flag: Bool, f: fn(Int, Int) -> Int) -> fn(Int) -> Int {
  case flag {
    True -> f |> identity
    False -> f |> identity
  }(1, _)
}

pub fn packed(flag: Bool, n: Int) -> BitArray {
  <<
    case flag {
      True -> n + 1
      False -> n + 1
    },
  >>
}

pub fn failing(flag: Bool, name: String) -> Nil {
  panic as case flag {
      True -> \"no \" <> name
      False -> \"no \" <> name
    }
}

pub fn total(flag: Bool) -> Int {
  let sum = case flag {
    True -> 1 + 2
    False -> 1 + 2
  }
  sum
}
"
    |> support.on_both_targets([rules.all_clauses_identical()])
    |> testing.diagnostics
    |> list.map(fn(found) { found.hint })
  let block = fn(body) {
    Some(
      "Write `{ "
      <> body
      <> " }` in place of the case, so it groups as the case did. If the compiler then can't infer a type, annotate it.",
    )
  }
  assert hints
    == [
      block("1 + 2"),
      block("-n"),
      block("-1"),
      block("f |> identity"),
      block("n + 1"),
      block("\"no \" <> name"),
      block("1 + 2"),
    ]
}

// A call body gets a block of its own where Gleam gives the `case` an
// argument, as a call before it: as a `use`'s function, where in its
// place `make(7)` would get the callback, and on the right of a pipe,
// where it would get the left.
pub fn all_clauses_identical_puts_a_call_body_given_an_argument_in_a_block_test() {
  let hints =
    "fn make(n: Int) -> fn(fn(Int) -> Int) -> Int {
  fn(next) { next(n) }
}

pub fn used(flag: Bool) -> Int {
  use n <- case flag {
    True -> make(7)
    False -> make(7)
  }
  n + 1
}

pub fn piped(flag: Bool) -> Int {
  fn(n) { n + 1 }
  |> case flag {
    True -> make(7)
    False -> make(7)
  }
}
"
    |> support.on_both_targets([rules.all_clauses_identical()])
    |> testing.diagnostics
    |> list.map(fn(found) { found.hint })
  let block =
    Some(
      "Write `{ make(7) }` in place of the case, so it groups as the case did. If the compiler then can't infer a type, annotate it.",
    )
  assert hints == [block, block]
}

// Such a body over several lines is named rather than written.
pub fn all_clauses_identical_puts_an_operator_body_over_lines_in_a_block_test() {
  let assert [Diagnostic(hint: Some(hint), ..)] =
    "pub fn grouped(flag: Bool) -> Int {
  2 * case flag {
    True -> 1
      + 2
    False -> 1
      + 2
  }
}
"
    |> support.on_both_targets([rules.all_clauses_identical()])
    |> testing.diagnostics
  assert hint
    == "Replace the case with the body its clauses share, in a block of its own, so it groups as the case did. If the compiler then can't infer a type, annotate it."
}

// Any other body is written alone, an operand's included: a literal, and
// a call that nothing gives an argument, a `let`'s value among them, and
// the left of a pipe.
pub fn all_clauses_identical_gives_any_other_body_alone_test() {
  let hints =
    "pub fn doubled(flag: Bool) -> Int {
  2 * case flag {
    True -> 3
    False -> 3
  }
}

pub fn called(flag: Bool, f: fn(Int) -> Int) -> Int {
  case flag {
    True -> f(1)
    False -> f(1)
  }
}

pub fn bound(flag: Bool, f: fn(Int) -> Int) -> Int {
  let n = case flag {
    True -> f(1)
    False -> f(1)
  }
  n
}

pub fn left(flag: Bool, f: fn(Int) -> Int) -> Int {
  case flag {
    True -> f(1)
    False -> f(1)
  }
  |> f
}
"
    |> support.on_both_targets([rules.all_clauses_identical()])
    |> testing.diagnostics
    |> list.map(fn(found) { found.hint })
  assert hints == list.repeat(Some(first_hint), 4)
}

// The edits applied, in the clean sample, give what the `case` gives.
pub fn all_clauses_identical_block_edits_give_the_same_value_test() {
  let seven = fn() { 7 }
  let add = fn(a, b) { a + b }
  assert flagged.grouped(True) == 6
  assert clean.grouped(True) == 6
  assert flagged.joined(True, seven, 2) == -2
  assert clean.joined(True, seven, 2) == -2
  assert flagged.captured(True, add)(2) == 3
  assert clean.captured(True, add)(2) == 3
  assert flagged.used(True) == 8
  assert clean.used(True) == 8
  assert flagged.piped(True) == 8
  assert clean.piped(True) == 8
}

// Names read from definitions
//
// A constructor with fields, named as a value, is a function the compiler
// makes where it's read, and a constant is written out where it's read.

// A module that the tests' sources import.
const definitions =
  "pub type Item {
  Item(Int)
  Empty
}

pub type Box {
  Box(constructor: fn(Int) -> Item)
}

pub const constructor = Item

pub const count = 1

pub fn local(n: Int) -> Item {
  Item(n)
}
"

// A constructor after its module's name or under an alias, and a constant
// that holds one, imported or after its module's name, or read by a
// shorthand field: each makes a function where it's read.
pub fn all_clauses_identical_is_silent_on_imported_constructor_values_test() {
  "import defs.{type Box, type Item, Item as Thing, constructor}

pub fn qualified(flag: Bool) -> fn(Int) -> Item {
  case flag {
    True -> defs.Item
    False -> defs.Item
  }
}

pub fn aliased(flag: Bool) -> fn(Int) -> Item {
  case flag {
    True -> Thing
    False -> Thing
  }
}

pub fn imported(flag: Bool) -> fn(Int) -> Item {
  case flag {
    True -> constructor
    False -> constructor
  }
}

pub fn qualified_constant(flag: Bool) -> fn(Int) -> Item {
  case flag {
    True -> defs.constructor
    False -> defs.constructor
  }
}

pub fn shorthand(flag: Bool) -> Box {
  case flag {
    True -> defs.Box(constructor:)
    False -> defs.Box(constructor:)
  }
}
"
  |> with_definitions
  |> testing.expect_none
}

// A constructor without fields, a constant that can't hold a function and
// a reference to a function, each after its module's name, make none.
pub fn all_clauses_identical_reports_imported_values_that_make_no_function_test() {
  "import defs.{type Item}

pub fn empty(flag: Bool) -> Item {
  case flag {
    True -> defs.Empty
    False -> defs.Empty
  }
}

pub fn count(flag: Bool) -> Int {
  case flag {
    True -> defs.count
    False -> defs.count
  }
}

pub fn reference(flag: Bool) -> fn(Int) -> Item {
  case flag {
    True -> defs.local
    False -> defs.local
  }
}
"
  |> with_definitions
  |> testing.expect_codes([code, code, code])
}

fn with_definitions(source: String) -> testing.Run {
  support.project_on_both_targets(
    "",
    [#("src/app.gleam", source), #("src/defs.gleam", definitions)],
    [rules.all_clauses_identical()],
  )
}

// Why: on Erlang, the two clauses of `clean.maker` make two functions,
// where its body at one place, `clean.one_maker`, makes the same one each
// time. They're compared where their type isn't known, as a dict's keys
// are.
@target(erlang)
pub fn all_clauses_identical_constructor_values_differ_by_where_they_are_made_test() {
  assert !same_either_way(clean.maker)
  assert same_either_way(clean.one_maker)
}

@target(erlang)
fn same_either_way(make: fn(clean.Role) -> a) -> Bool {
  make(clean.Admin) == make(clean.Guest)
}

// The upsert hint
//
// It needs girard's answer that the call is gleam_stdlib's `dict.upsert`.
// Without it, the finding stays, with the first hint.

const upsert =
  "import gleam/dict.{type Dict}
import gleam/option.{None, Some}

pub fn mark(seen: Dict(String, Bool), key: String) -> Dict(String, Bool) {
  dict.upsert(seen, key, fn(entry) {
    case entry {
      Some(_) -> True
      None -> True
    }
  })
}
"

const first_hint =
  "Replace the case with the body its clauses share. If the compiler then can't infer a type, annotate it."

// girard can't type `mark`, so the call isn't resolved: the finding has
// the first hint, beside the note on the gap. Its bodies are literals, as
// a constructor without girard's answer leaves the rule silent.
pub fn all_clauses_identical_gives_the_first_hint_over_a_gap_test() {
  let found =
    "import gleam/dict.{type Dict}
import gleam/option.{None, Some}

pub fn mark(seen: Dict(String, Int), key: String) -> Dict(String, Int) {
  let _ = 1 + \"one\"
  dict.upsert(seen, key, fn(entry) {
    case entry {
      Some(_) -> 1
      None -> 1
    }
  })
}
"
    |> support.on_both_targets([rules.all_clauses_identical()])
    |> testing.diagnostics
  assert list.map(found, fn(found) { found.code })
    == ["grice/untyped-definition", code]
  assert list.filter_map(found, fn(found) {
      case found.code == code {
        True -> option.to_result(found.hint, Nil)
        False -> Error(Nil)
      }
    })
    == [first_hint]
}

// A dependency added in place of the stdlib's `gleam/dict` isn't the
// stdlib's, so its `upsert` gets the first hint.
pub fn all_clauses_identical_gives_the_first_hint_where_a_dependency_replaces_the_dict_test() {
  let assert [Diagnostic(code: found, hint: Some(hint), ..)] =
    testing.project([
      #("gleam.toml", "target = \"erlang\"\n"),
      #("src/app.gleam", upsert),
    ])
    |> testing.with_dependency(
      module: "gleam/dict",
      source: "import gleam/option

pub type Dict(k, v)

pub fn upsert(
  in dict: Dict(k, v),
  update key: k,
  with fun: fn(option.Option(v)) -> v,
) -> Dict(k, v) {
  dict
}
",
    )
    |> testing.run([rules.all_clauses_identical()])
    |> testing.diagnostics
  assert found == code
  assert hint == first_hint
}

// With the installed stdlib, the same call gets the upsert hint.
pub fn all_clauses_identical_gives_the_upsert_hint_with_the_stdlib_test() {
  let assert [Diagnostic(hint: Some(hint), ..)] =
    upsert
    |> support.on_both_targets([rules.all_clauses_identical()])
    |> testing.diagnostics
  assert hint
    == "The callback gives the same value whether the key is in the dict or not: `dict.insert` sets that value in one call. If the compiler then can't infer a type, annotate it."
}

// A body that calls a function, which the upsert hint would run before the
// lookup `dict.upsert` makes.
const upsert_calling =
  "import gleam/dict.{type Dict}
import gleam/option.{None, Some}

fn fresh() -> Bool {
  True
}

pub fn mark(seen: Dict(String, Bool), key: String) -> Dict(String, Bool) {
  dict.upsert(seen, key, fn(entry) {
    case entry {
      Some(_) -> fresh()
      None -> fresh()
    }
  })
}
"

// On Erlang the lookup can't raise, so the body can run before it.
pub fn all_clauses_identical_gives_the_upsert_hint_on_erlang_where_the_body_runs_code_test() {
  let assert [Diagnostic(hint: Some(hint), ..)] =
    upsert_calling
    |> support.on_target("erlang", [rules.all_clauses_identical()])
    |> testing.diagnostics
  assert hint
    == "The callback gives the same value whether the key is in the dict or not: `dict.insert` sets that value in one call. If the compiler then can't infer a type, annotate it."
}

// On JavaScript the lookup can raise, as when hashing a long list
// overflows the stack, so the body keeps its place in the callback.
pub fn all_clauses_identical_gives_the_first_hint_on_javascript_where_the_body_runs_code_test() {
  let assert [Diagnostic(hint: Some(hint), ..)] =
    upsert_calling
    |> support.on_target("javascript", [rules.all_clauses_identical()])
    |> testing.diagnostics
  assert hint == first_hint
}

// The bodies it skips

// An `@external` for Erlang replaces the body on a project whose target is
// Erlang, so the rule skips it there; on JavaScript the body runs, and the
// rule reads it.
pub fn all_clauses_identical_skips_a_body_an_external_replaces_test() {
  let source =
    "@external(erlang, \"app_ffi\", \"pick\")
pub fn pick(ready: Bool) -> Int {
  case ready {
    True -> 1
    False -> 1
  }
}
"
  source
  |> support.on_target("erlang", [rules.all_clauses_identical()])
  |> testing.expect_none
  source
  |> support.on_target("javascript", [rules.all_clauses_identical()])
  |> testing.expect_codes([code])
}

// The mirror: an `@external` for JavaScript replaces the body on a project
// whose target is JavaScript, and leaves it to run on Erlang.
pub fn all_clauses_identical_skips_a_body_a_javascript_external_replaces_test() {
  let source =
    "@external(javascript, \"./app_ffi.mjs\", \"pick\")
pub fn pick(ready: Bool) -> Int {
  case ready {
    True -> 1
    False -> 1
  }
}
"
  source
  |> support.on_target("erlang", [rules.all_clauses_identical()])
  |> testing.expect_codes([code])
  source
  |> support.on_target("javascript", [rules.all_clauses_identical()])
  |> testing.expect_none
}

// What the compiler reports
//
// Each function below has a `case` whose clauses all give the same value,
// where the compiler reports a clause as unreachable, or the subject as a
// literal or a value it builds only to match. The rule is silent at each.

// The compiler knows the variant of each subject, written as a value,
// bound to one, given by a block whose statements bind or narrow it, or
// narrowed by a `case`, `let assert` or `as`, and reports the clause that
// can't match it, or the subject.
pub fn all_clauses_identical_is_silent_where_the_compiler_knows_the_subject_test() {
  support.known_subjects(fn(matched, missed) {
    matched <> " -> 1\n" <> missed <> " -> 1"
  })
  |> support.beside_variants([rules.all_clauses_identical()])
  |> testing.expect_none
}

// The compiler reports a match on an Int literal, whose clauses need a
// catch-all.
pub fn all_clauses_identical_is_silent_on_an_int_literal_test() {
  "pub fn literal() -> Int {
  case 1 {
    1 -> 2
    _ -> 2
  }
}
"
  |> support.on_both_targets([rules.all_clauses_identical()])
  |> testing.expect_none
}

// A clause that earlier clauses cover, alone or together, or that an
// earlier alternative of its own covers, by value, by an alias of the
// constructor, or by labels in another order; and a segment the compiler
// finds impossible.
pub fn all_clauses_identical_is_silent_past_an_unreachable_clause_test() {
  "import variants.{type Named, type T, A, A as AliasA, B, Named}

pub fn catch_all_first(r: T) -> Int {
  case r {
    _ -> 1
    A(_) -> 1
  }
}

pub fn union_bool(x: Bool) -> Int {
  case x {
    True -> 1
    False -> 1
    _ -> 1
  }
}

pub fn union_list(xs: List(Int)) -> Int {
  case xs {
    [] -> 1
    [_, ..] -> 1
    _ -> 1
  }
}

pub fn int_spelling(n: Int) -> Int {
  case n {
    1 -> 1
    0x1 -> 1
    _ -> 1
  }
}

pub fn float_spelling(x: Float) -> Int {
  case x {
    1.0 -> 1
    1.0 -> 1
    _ -> 1
  }
}

pub fn own_literal(n: Int) -> Int {
  case n {
    1 | 0x1 -> 1
    _ -> 1
  }
}

pub fn own_constructor(x: T) -> Int {
  case x {
    A(_) | A(_) -> 1
    B -> 1
  }
}

pub fn aliases(x: T) -> Int {
  case x {
    A(_) -> 1
    AliasA(_) -> 1
    B -> 1
  }
}

pub fn labels(value: Named) -> Int {
  case value {
    Named(a: 0, b: 1) -> 1
    Named(b: 1, a: 0) -> 1
    Named(..) -> 1
  }
}

pub fn impossible(b: BitArray) -> Int {
  case b {
    <<256>> -> 1
    _ -> 1
  }
}
"
  |> support.beside_variants([rules.all_clauses_identical()])
  |> testing.expect_none
}

// The compiler compares `0.0` and `-0.0` equal, and finds one after the
// other unreachable in some builds and not in others, by how it hashes
// them, so these can't be samples: the rule counts the two zeros as one
// value, on both targets, and leaves such a `case` alone. `1.0` and
// `-1.0` stay apart, so a `case` of them is reported.
pub fn all_clauses_identical_is_silent_past_a_zero_of_the_other_sign_test() {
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
  |> support.on_both_targets([rules.all_clauses_identical()])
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
  |> support.on_both_targets([rules.all_clauses_identical()])
  |> testing.expect_codes([code])
}

// The compiler reads `0`, `-0` and `-0x0` as one value and reports a
// clause after an earlier one of them, so these can't be samples. The rule
// reads them as one too, on both runtimes, and leaves the `case` alone: on
// JavaScript a negative zero hashes apart from `0`, so, past an earlier
// `2`, a lookup among the earlier literals can miss it.
pub fn all_clauses_identical_is_silent_past_an_int_zero_of_the_other_sign_test() {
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
  |> support.on_both_targets([rules.all_clauses_identical()])
  |> testing.expect_none
}

// Where the compiler is silent

// A variable a clause binds from a value that isn't open isn't open
// either, though the compiler reports only the outer `case`: a finding
// missed, never one the compiler gives.
pub fn all_clauses_identical_leaves_alone_a_subject_bound_from_a_value_test() {
  "import variants.{A, B}

pub fn inner() -> Int {
  case Ok(A(1)) {
    Ok(inner) ->
      case inner {
        A(_) -> 1
        B -> 1
      }
    Error(Nil) -> 0
  }
}
"
  |> support.beside_variants([rules.all_clauses_identical()])
  |> testing.expect_none
}
