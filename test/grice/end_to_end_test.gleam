//// grice run the way a client runs it: through `gleam run`, on fixture
//// projects whose target is JavaScript, with an entry module in `dev/`
//// that runs two rules of their own, one syntactic and one typed, and
//// with `gleam run -m grice`, which runs the default rule set over an app
//// of its own.
////
//// There are two clients, written from the same constants, with the same
//// `gleam.toml` and `src/`. `build/fixtures/cli/` runs grice on Erlang,
//// and `build/fixtures/cli-javascript/` on JavaScript: its `dev/` also
//// calls a function only its own `.mjs` file implements, so it can only
//// run there. Each scenario runs on both, the test checks that both give
//// the same exit code and streams once each fixture's absolute path is
//// `<root>`, and the snapshot holds that outcome, or the test checks the
//// parts of it it's about. The JavaScript client
//// runs its own entry module as its own command does, on the project's
//// configured target; every other run names its target: the Erlang
//// client's, which isn't the project's, and the built-in rules', a module
//// of grice's, which would otherwise run on Erlang.
////
//// Each fixture keeps its build and its manifest between runs, so only its
//// first run resolves its dependencies, which needs the network. Each test
//// writes the files it needs over them. The first scenario of a test run
//// builds each fixture, which resolves the dependencies and compiles grice
//// for the compiler in use, so no scenario's standard error holds that
//// output; the JavaScript one is built with `--warnings-as-errors`, so a
//// JavaScript client's build of grice stays clean. A later rebuild of a
//// changed file prints nothing, as the fixtures have no warnings, so each
//// scenario's standard error holds only what grice writes.
////
//// The compiler never checks a definition for the other target, so on
//// Erlang the `@target(javascript)` function with a type error compiles,
//// while grice lints for the configured JavaScript target, where girard
//// can't type it: a coverage gap from code `gleam run` accepts. On
//// JavaScript the compiler rejects it, so the `--strict` scenario, which
//// fails over that gap, runs on Erlang only.

import birdie
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/string
import grice/support

// Scenarios
//
// One real run each on both runtimes, with the exit code and both streams
// snapshotted.

pub fn human_output_from_a_subdirectory_test() {
  on_both(app, toml, in: "dev", module: "lint", flags: [])
  |> birdie.snap(title: "end to end: human output from a subdirectory")
}

pub fn json_output_test() {
  on_both(app, toml, in: "", module: "lint", flags: ["--format", "json"])
  |> birdie.snap(title: "end to end: json output")
}

pub fn warnings_as_errors_fails_over_a_warning_test() {
  on_both(app, toml, in: "", module: "lint", flags: ["--warnings-as-errors"])
  |> birdie.snap(title: "end to end: warnings as errors fails over a warning")
}

pub fn an_invalid_configuration_has_no_result_test() {
  on_both(app, invalid_toml, in: "", module: "lint", flags: [])
  |> birdie.snap(title: "end to end: an invalid configuration has no result")
}

// grice's own diagnostics have no URL, as the loader makes them.
pub fn an_invalid_configuration_in_json_has_no_url_test() {
  let #(status, stdout, stderr) =
    outcome_on_both(app, invalid_toml, "", "lint", ["--format", "json"])
  assert status == 2
  assert stderr == ""
  let diagnostic = {
    use code <- decode.field("code", decode.string)
    use url <- decode.field("url", decode.optional(decode.string))
    decode.success(#(code, url))
  }
  assert json.parse(stdout, decode.at(["diagnostics"], decode.list(diagnostic)))
    == Ok([#("grice/invalid-config", None)])
}

pub fn an_unknown_option_is_a_usage_error_test() {
  on_both(app, toml, in: "", module: "lint", flags: ["--nope"])
  |> birdie.snap(title: "end to end: an unknown option is a usage error")
}

// The default rule set runs on an app of its own, whose findings it
// reports.
pub fn the_built_in_rules_run_with_gleam_run_m_grice_test() {
  on_both(built_in_app, toml, in: "", module: "grice", flags: [])
  |> birdie.snap(title: "end to end: the built-in rules")
}

pub fn strict_fails_over_a_coverage_gap_test() {
  run(erlang, toml, app <> gap, in: "", module: "lint", flags: ["--strict"])
  |> describe
  |> birdie.snap(title: "end to end: strict fails over a coverage gap")
}

// Helpers
//
// The fixture's files, and running `gleam` on it.

const toml =
  "name = \"cli_fixture\"
version = \"1.0.0\"
target = \"javascript\"

[dependencies]
gleam_stdlib = \">= 0.44.0 and < 2.0.0\"

[dev_dependencies]
grice = { path = \"../../..\" }
glance = \">= 7.0.0 and < 8.0.0\"
girard = \">= 4.0.2 and < 5.0.0\"
"

// `toml` with a key grice doesn't know.
const invalid_toml = toml <> "\n[tools.grice]\nnope = 1\n"

const app =
  "import gleam/int

pub fn main() -> Nil {
  let _ = int.parse(\"1\")
  Nil
}

pub fn unreachable() -> Nil {
  panic as \"This never runs.\"
}

pub fn hidden() -> Nil {
  // grice-ignore cli_fixture/no-panic: The tests show a hidden finding.
  panic as \"Neither does this.\"
}
"

// The app the default rule set runs on, with a finding for a syntax rule
// and one for a typed rule, and code that only the packs flag, so the run
// shows that `gleam run -m grice` runs the default set alone: a map then a
// flatten in `parse_positive`, a field set to the value it has in
// `revisit`, a length compared with 0 and an operation that is always
// False in `has_name`, a random number that is always 0 in `roll`, and a
// guarded clause that repeats an earlier one and a `case` whose clauses
// give the same value in `size`.
const built_in_app =
  "import gleam/int
import gleam/io
import gleam/result
import gleam/string

pub fn main() -> Nil {
  io.println(greeting(\"Lucy\"))
}

pub fn greeting(name: String) -> String {
  case string.length(name) == 0 {
    True -> \"Hello!\"
    False -> echo \"Hello, \" <> name
  }
}

pub fn parse_positive(text: String) -> Result(Int, Nil) {
  int.parse(text) |> result.map(positive) |> result.flatten
}

fn positive(number: Int) -> Result(Int, Nil) {
  case number > 0 {
    True -> Ok(number)
    False -> Error(Nil)
  }
}

pub type Visit {
  Visit(name: String, count: Int, last: Int)
}

pub fn revisit(visit: Visit) -> Visit {
  Visit(..visit, count: visit.count + 1, name: visit.name)
}

pub fn has_name(name: String) -> Bool {
  string.length(name) >= 0 && False
}

pub fn roll() -> Int {
  int.random(1)
}

pub fn size(count: Int, limit: Int) -> String {
  case count {
    n if n > limit -> \"large\"
    m if m > limit -> \"large\"
    _ -> \"large\"
  }
}
"

const gap =
  "
@target(javascript)
pub fn broken() -> Int {
  \"not an int\"
}
"

// The entry module's imports, which come before `main`.
const lint_imports =
  "import girard
import glance
import grice
import grice/facts
import grice/rule
"

// The entry module's rules, which come after `main`.
const lint_rules =
  "
fn no_panic() -> rule.Rule {
  rule.module(\"cli_fixture/no-panic\", title: \"Panic in the code\")
  |> rule.with_context(initial: Nil)
  |> rule.on_expression(fn(context, expression, _facts) {
    case expression {
      glance.Panic(location:, ..) -> #(context, [
        rule.report(at: location, label: \"This panics\"),
      ])
      _ -> #(context, [])
    }
  })
  |> rule.build
}

fn discarded_result() -> rule.Rule {
  rule.module(\"cli_fixture/discarded-result\", title: \"Result discarded\")
  |> rule.typed
  |> rule.with_context(initial: Nil)
  |> rule.on_statement(fn(context, statement, module_facts) {
    case statement {
      glance.Assignment(
        location:,
        kind: glance.Let,
        pattern: glance.PatternDiscard(..),
        value:,
        ..,
      ) ->
        case facts.type_of(module_facts, value.location) {
          Ok(girard.Named(module: \"gleam\", name: \"Result\", ..)) -> #(
            context,
            [rule.report(at: location, label: \"This discards a `Result`\")],
          )
          Ok(_) | Error(_) -> #(context, [])
        }
      _ -> #(context, [])
    }
  })
  |> rule.build
}
"

// A client of grice: its fixture's name, the target `gleam run` compiles
// it for, and its `dev/` files.
type Client {
  Client(name: String, target: String, dev: List(#(String, String)))
}

// The client that runs grice on Erlang.
const erlang =
  Client(
    name: "cli",
    target: "erlang",
    dev: [
      #("dev/lint.gleam", lint_imports <> "
pub fn main() -> Nil {
  grice.run([no_panic(), discarded_result()])
}
" <> lint_rules),
    ],
  )

// The client that runs grice on JavaScript. Its entry module calls a
// function only its `.mjs` file implements first, so `gleam run` can't
// compile it for Erlang.
const javascript =
  Client(
    name: "cli-javascript",
    target: "javascript",
    dev: [
      #("dev/lint.gleam", "import native\n" <> lint_imports <> "
pub fn main() -> Nil {
  let _ = native.greeting()
  grice.run([no_panic(), discarded_result()])
}
" <> lint_rules),
      #(
        "dev/native.gleam",
        "@external(javascript, \"./native_ffi.mjs\", \"greeting\")
pub fn greeting() -> String
",
      ),
      #(
        "dev/native_ffi.mjs",
        "export function greeting() {\n  return \"Hello from JavaScript\";\n}\n",
      ),
    ],
  )

// Run a scenario on both clients, with `src/app.gleam` holding `app`,
// check that they agree, and describe the outcome.
fn on_both(
  app: String,
  gleam_toml: String,
  in directory: String,
  module module: String,
  flags flags: List(String),
) -> String {
  describe(outcome_on_both(app, gleam_toml, directory, module, flags))
}

// Run a scenario on both clients as `on_both` does, and give the exit code
// and both streams they agree on.
fn outcome_on_both(
  app: String,
  gleam_toml: String,
  directory: String,
  module: String,
  flags: List(String),
) -> #(Int, String, String) {
  let on_erlang = run(erlang, gleam_toml, app, directory, module, flags)
  let on_javascript = run(javascript, gleam_toml, app, directory, module, flags)
  assert on_javascript == on_erlang
  on_erlang
}

// An outcome as the snapshots show it.
fn describe(outcome: #(Int, String, String)) -> String {
  let #(status, stdout, stderr) = outcome
  [
    "exit: " <> int.to_string(status),
    "stdout:\n" <> stdout,
    "stderr:\n" <> stderr,
  ]
  |> string.join("\n\n")
}

// Write `client`'s fixture with `gleam_toml` and `app`, build it, run
// `gleam run -m <module> -- <flags>` in its directory `directory`, and
// give its exit code and both streams, with the fixture's absolute path as
// `<root>`. Only the JavaScript client's own entry module runs on the
// configured target; every other run names the client's.
fn run(
  client: Client,
  gleam_toml: String,
  app: String,
  in directory: String,
  module module: String,
  flags flags: List(String),
) -> #(Int, String, String) {
  let fixture = support.fixture_directory(client.name)
  support.write_files(fixture, [
    #("gleam.toml", gleam_toml),
    #("src/app.gleam", app),
    ..client.dev
  ])
  support.once("build the end-to-end fixture " <> client.name, fn() {
    let #(status, stdout, stderr) =
      gleam(client, "", [
        "build",
        "--target",
        client.target,
        "--warnings-as-errors",
      ])
    assert status == 0 as { stdout <> stderr }
  })
  let target = case client.target, module {
    "javascript", "lint" -> []
    _, _ -> ["--target", client.target]
  }
  let #(status, stdout, stderr) =
    gleam(client, directory, [
      "run",
      "--no-print-progress",
      ..list.append(target, ["-m", module, "--", ..flags])
    ])
  let root = support.absolute(fixture)
  #(
    status,
    string.replace(stdout, root, "<root>"),
    string.replace(stderr, root, "<root>"),
  )
}

// Run `gleam` in the directory `directory` of `client`'s fixture.
fn gleam(
  client: Client,
  directory: String,
  arguments: List(String),
) -> #(Int, String, String) {
  let fixture = support.absolute(support.fixture_directory(client.name))
  let directory = case directory {
    "" -> fixture
    _ -> fixture <> "/" <> directory
  }
  let assert Ok(outcome) =
    support.run_gleam(
      directory,
      arguments,
      support.stderr_file(client.name <> "-stderr"),
    )
    as "The end-to-end tests run the gleam on PATH, and there's none."
  outcome
}
