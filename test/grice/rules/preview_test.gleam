//// Tests for the preview pack as a whole: its rules, running it beside the
//// other sets, hiding what it reports like any rule's, and the standard
//// library its rules read, which only gleam_stdlib's own modules are.

import gleam/list
import grice/diagnostic
import grice/rule
import grice/rules
import grice/support
import grice/testing

// The pack

pub fn preview_has_its_rules_as_warnings_test() {
  let codes = list.map(rules.preview(), rule.code)
  assert codes
    == [
      "grice_rules/constant-length-comparison",
      "grice_rules/random-always-zero",
    ]
  assert list.map(rules.preview(), rule.url)
    == list.map(codes, support.built_in_url)
  // With the installed stdlib, each call is the stdlib's.
  let found =
    one_finding_each
    |> support.on_both_targets(rules.preview())
    |> testing.diagnostics
  assert list.map(found, fn(found) { found.code }) == codes
  assert list.all(found, fn(found) { found.severity == diagnostic.Warning })
}

// The runner rejects a rule set with a code twice, so the run shows that
// the four sets share none.
pub fn preview_runs_beside_the_other_sets_test() {
  let all =
    rules.default()
    |> list.append(rules.simplify())
    |> list.append(rules.library())
    |> list.append(rules.preview())
  let codes = list.map(all, rule.code)
  assert list.unique(codes) == codes
  support.project_on_both_targets(
    "name = \"app\"\n",
    [#("src/app.gleam", one_finding_each)],
    all,
  )
  |> testing.expect_codes(list.map(rules.preview(), rule.code))
}

// A module with one finding for each rule of the pack, in the pack's
// order, and none for the other sets.
const one_finding_each =
  "import gleam/int
import gleam/list

pub fn counted(items: List(Int)) -> Bool {
  list.length(items) >= 0
}

pub fn coin() -> Int {
  int.random(1)
}
"

// Hiding

const one_finding =
  "import gleam/int

pub fn coin() -> Int {
  int.random(1)
}
"

pub fn a_preview_finding_is_hidden_by_an_ignore_test() {
  support.project_on_both_targets(
    "[[tools.grice.ignore]]
paths = [\"src/app.gleam\"]
rules = [\"grice_rules/random-always-zero\"]
reason = \"The coin is fixed while the game is tested.\"
",
    [#("src/app.gleam", one_finding)],
    rules.preview(),
  )
  |> testing.expect_none
}

pub fn a_preview_finding_is_hidden_by_a_suppression_test() {
  "import gleam/int

pub fn coin() -> Int {
  // grice-ignore grice_rules/random-always-zero: The coin is fixed while the game is tested.
  int.random(1)
}
"
  |> support.on_both_targets(rules.preview())
  |> testing.expect_none
}

// The standard library
//
// Its rules claim what gleam_stdlib's functions return, so they read a
// call only where gleam_stdlib supplies the module girard resolved it to.

// A project with its own `gleam/int` and `gleam/list`, as a project that
// doesn't depend on gleam_stdlib can have, means something else by the
// same calls.
pub fn preview_is_silent_on_modules_the_project_supplies_test() {
  support.project_on_both_targets(
    "",
    [
      #("src/app.gleam", one_finding_each),
      #("src/gleam/int.gleam", "pub fn random(max: Int) -> Int {\n  max\n}\n"),
      #(
        "src/gleam/list.gleam",
        "pub fn length(of items: List(a)) -> Int {\n  -1\n}\n",
      ),
    ],
    rules.preview(),
  )
  |> testing.expect_none
}

// A dependency added in place of the stdlib's `gleam/int` isn't the
// stdlib's, while `gleam/list` still is.
pub fn preview_is_silent_on_a_module_a_dependency_replaces_test() {
  testing.project([
    #("gleam.toml", "target = \"erlang\"\n"),
    #("src/app.gleam", one_finding_each),
  ])
  |> testing.with_dependency(
    module: "gleam/int",
    source: "pub fn random(max: Int) -> Int {\n  max\n}\n",
  )
  |> testing.run(rules.preview())
  |> testing.expect_codes(["grice_rules/constant-length-comparison"])
}
