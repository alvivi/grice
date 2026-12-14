//// What the tests share: fixture projects, the sources and rules more
//// than one test module runs, ways to read diagnostics, what the tests
//// need from the runtime, on both targets, and running the `gleam` on
//// `PATH`. Most projects are built in memory with `project`.
//// The tests that read from disk write the tree they need under
//// `build/fixtures/<test>/`, which git ignores and the compiler doesn't
//// read, and delete it afterwards, except the end-to-end fixture, which
//// keeps its build between runs.

import girard
import glance
import gleam/bit_array
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set
import gleam/string
import grice/diagnostic.{type Diagnostic, Diagnostic, Span}
import grice/facts.{type ModuleFacts, type Syntax, type Typed}
import grice/fixture_rules
import grice/internal/cli
import grice/internal/config
import grice/internal/line_index
import grice/internal/loader.{type Project}
import grice/internal/runner.{type Linted}
import grice/internal/stats
import grice/internal/typing
import grice/rule.{type Report, type Rule}
import grice/testing
import simplifile

// Projects in memory
//
// Projects loaded with `loader.load` from files the test gives, and the
// sources that tests in more than one module run rules over.

/// The project with the `gleam.toml` text `toml`, the files of `files`,
/// `#(path, source)` with root-relative paths, and the dependency modules
/// of `dependencies`, `#(module name, source)`, loaded with `loader.load`.
pub fn project(
  toml: String,
  files: List(#(String, String)),
  dependencies: List(#(String, String)),
) -> Project {
  project_with(
    toml,
    files,
    dependencies,
    scope: loader.LoadLintSet,
    unreadable: [],
  )
}

/// The project of `files`, with the `gleam.toml` text `toml`, loaded whole,
/// as a run with a rule built with `rule.whole_project` loads it.
pub fn whole_project(toml: String, files: List(#(String, String))) -> Project {
  project_with(toml, files, [], scope: loader.LoadWholeProject, unreadable: [])
}

/// The project as `project` loads it, with `scope`, and with each path of
/// `unreadable` among the project's files, but one that can't be read.
pub fn project_with(
  toml: String,
  files: List(#(String, String)),
  dependencies: List(#(String, String)),
  scope scope: loader.Load,
  unreadable unreadable: List(String),
) -> Project {
  let assert Ok(project) =
    load_with(toml, files, dependencies, scope:, unreadable:)
  project
}

/// What `loader.load` gives for the project `project_with` describes, a
/// failure included.
pub fn load_with(
  toml: String,
  files: List(#(String, String)),
  dependencies: List(#(String, String)),
  scope scope: loader.Load,
  unreadable unreadable: List(String),
) -> Result(Project, loader.LoadError) {
  let assert Ok(parsed) = config.parse(toml)
  let sources = dict.from_list(files)
  loader.load(
    root: "app",
    config: parsed,
    paths: list.append(list.map(files, fn(file) { file.0 }), unreadable),
    read: fn(path) {
      dict.get(sources, path)
      |> result.map(bit_array.from_string)
      |> result.replace_error("No such file")
    },
    installed: installed(dependencies),
    scope:,
  )
}

/// Installed dependencies of the modules of `sources`, each
/// `#(module name, source)`, with no package missing and no module that
/// gleam_stdlib supplies.
pub fn installed(sources: List(#(String, String))) -> loader.Installed {
  loader.Installed(
    sources: dict.from_list(sources),
    missing: [],
    stdlib_modules: set.new(),
  )
}

/// The diagnostics of a run of `rules` over the project of `files`, with
/// the default configuration.
pub fn run_files(
  files: List(#(String, String)),
  rules: List(Rule),
) -> List(Diagnostic) {
  run_files_with("", files, rules)
}

/// The diagnostics of a run of `rules` over the project with the
/// `gleam.toml` text `toml` and the files of `files`.
pub fn run_files_with(
  toml: String,
  files: List(#(String, String)),
  rules: List(Rule),
) -> List(Diagnostic) {
  let assert Ok(runner.Linted(diagnostics:, ..)) =
    runner.run(project(toml, files, []), rules)
  diagnostics
}

/// A package where `a` imports `b` on Erlang and `b` imports `a` on
/// JavaScript, which the compiler accepts on both targets. On each target,
/// `from_other` calls into the other module, and is left out of the
/// module the other target compiles it for.
pub const crossed = [
  #(
    "src/a.gleam",
    "@target(erlang)\nimport b\npub type A {\n  A\n}\n@target(erlang)\npub fn from_other() { b.make() }\npub fn make() { A }\n",
  ),
  #(
    "src/b.gleam",
    "@target(javascript)\nimport a\npub type B {\n  B\n}\n@target(javascript)\npub fn from_other() { a.make() }\npub fn make() { B }\n",
  ),
]

/// A module with two `echo`s, the second with a message.
pub const echoes = "pub fn main() {\n  echo 1\n  echo 2 as \"two\"\n}\n"

/// A module that discards a prelude `Result` twice, with a function girard
/// can't type.
pub const discards =
  "fn parse() -> Result(Int, Nil) {
  Ok(1)
}

pub fn main() {
  let _ = parse()
  let _ = 1
  let _ = Ok(\"two\")
  Nil
}

// girard can't type this function, and neither could the compiler.
pub fn skipped() {
  let _ = parse()
  1 + \"one\"
}
"

/// The dependency module `dep/box`.
pub const box =
  "pub type Box {\n  Box(content: String)\n}\n\npub fn shout(text: String) -> String {\n  text\n}\n"

/// A module with something for every type query to answer, which imports
/// `dep/box`.
pub const queried =
  "import dep/box

pub type Point {
  Point(x: Int, y: Int)
}

pub const origin = Point(0, 0)

pub fn identity(value) {
  value
}

pub fn main() {
  let n = 42
  let loud = box.shout(\"hi\")
  let same = identity(n)
  let piped = \"hey\" |> box.shout
  let point = Point(1, 2)
  let x = point.x
  let f = fn(v) { v }
  f(same)
}
"

/// A typed run, in memory, that shows every kind of diagnostic and gap a
/// completed run can: `fixture/no-echo` findings, one of them hidden, both
/// suppression warnings, a parse error, a definition girard couldn't type,
/// a module it returned nothing for, an import it couldn't use directly
/// and one reached through a dependency, a missing package, and a
/// whole-project rule that didn't run, since a module doesn't parse and a
/// test module can't be read.
pub fn showcase() -> #(Project, Linted) {
  let project =
    loader.Project(
      ..project_with(
        "",
        showcase_files,
        showcase_dependencies,
        scope: loader.LoadWholeProject,
        unreadable: ["test/app_test.gleam"],
      ),
      missing_dependencies: [
        loader.Package("hexdep", loader.Hex, "build/packages/hexdep"),
      ],
    )
  let assert Ok(linted) =
    runner.run_with(
      project,
      [
        fixture_rules.no_echo(),
        fixture_rules.discarded_result(),
        whole_project_view(),
      ],
      infer: fn(project, modules) {
        typing.infer(project, typing.resolver(project), modules)
        |> dict.delete("lonely")
      },
    )
  #(project, linted)
}

const showcase_files = [
  #(
    "src/app.gleam",
    "pub fn main() {
  // grice-ignore fixture/no-echo: The test shows a hidden diagnostic.
  echo 1
  echo 2
}

// grice-ignore fixture/no-echo: Nothing here prints.
pub fn quiet() {
  1
}

// grice-ignore fixture/no-echo
pub fn skipped() {
  1 + \"one\"
}
",
  ),
  #("src/broken.gleam", "pub fn ("),
  #(
    "src/dependent.gleam",
    "import dep/outer\n\npub fn main() {\n  outer.value()\n}\n",
  ),
  #("src/lonely.gleam", "pub fn main() {\n  2\n}\n"),
  #("src/nameless.gleam", "import nowhere\n"),
]

const showcase_dependencies = [
  #("dep/outer", "import dep/inner\n\npub fn value() {\n  3\n}\n"),
  #("dep/inner", "pub const x = 1\npub fn ("),
]

// Built-in rules
//
// A built-in rule is tested on its samples, ordinary modules under
// `test/grice/rules/samples/` that every build compiles, and on in-memory
// sources of forms the compiler warns on. Each is linted as a project
// whose target is Erlang and as one whose target is JavaScript, and both
// runs must show the same diagnostics.

/// The source of the sample `name`, such as `no_echo_flagged`, read from
/// `test/grice/rules/samples/`.
pub fn sample(name: String) -> String {
  read_sample("test/grice/rules/samples/" <> name <> ".gleam")
}

/// The source of the module `name` that a rule's samples import, such as
/// `hidden`, read from `test/grice/internal/rules/samples/`, where the
/// compiler treats it as internal.
pub fn internal_sample(name: String) -> String {
  read_sample("test/grice/internal/rules/samples/" <> name <> ".gleam")
}

/// The foreign source `file`, such as `needlessly_public_function_ffi.erl`,
/// read from `test/grice/rules/samples/`, beside the samples whose modules
/// it calls.
pub fn foreign_sample(file: String) -> String {
  read_sample("test/grice/rules/samples/" <> file)
}

fn read_sample(path: String) -> String {
  let assert Ok(source) = simplifile.read(path) as { "can't read " <> path }
  source
}

/// The documentation URL of the built-in rule with the code `code`: its
/// section of the rule reference on the main branch, whose anchor is the
/// code without `grice_rules/`.
pub fn built_in_url(code: String) -> Option(String) {
  let assert "grice_rules/" <> name = code
    as { code <> " isn't a built-in's code" }
  Some("https://github.com/alvivi/grice/blob/main/docs/RULES.md#" <> name)
}

/// Run `rules` over `source` as the project's `src/app.gleam`, on both
/// targets, as `project_on_both_targets` does.
pub fn on_both_targets(source: String, rules: List(Rule)) -> testing.Run {
  project_on_both_targets("", [#("src/app.gleam", source)], rules)
}

/// Run `rules` over `source` as the project's `src/app.gleam`, with a
/// `gleam.toml` that sets `target` to `target`, `erlang` or `javascript`:
/// for a rule whose findings depend on the target, which
/// `on_both_targets` can't check.
pub fn on_target(
  source: String,
  target: String,
  rules: List(Rule),
) -> testing.Run {
  project_on_target(target, "", [#("src/app.gleam", source)], rules)
}

/// Run `rules` over the project of `files`, `#(path, source)`, once with a
/// `gleam.toml` that sets `target` to `erlang` and once to `javascript`,
/// each followed by the `gleam.toml` text `toml`. Check that both runs show
/// the same diagnostics, byte spans included, and return the Erlang run,
/// whose render is the one to snapshot: a render shows each fixture's
/// files, so the two runs' renders differ.
pub fn project_on_both_targets(
  toml: String,
  files: List(#(String, String)),
  rules: List(Rule),
) -> testing.Run {
  let erlang = project_on_target("erlang", toml, files, rules)
  let javascript = project_on_target("javascript", toml, files, rules)
  assert testing.diagnostics(erlang) == testing.diagnostics(javascript)
    as {
      "The two targets' diagnostics differ.\n\nOn Erlang:\n\n"
      <> testing.render(erlang)
      <> "\nOn JavaScript:\n\n"
      <> testing.render(javascript)
    }
  erlang
}

/// Run `rules` over the project of `files`, `#(path, source)`, with a
/// `gleam.toml` that sets `target` to `target`, `erlang` or `javascript`,
/// followed by the `gleam.toml` text `toml`: as `on_target` does for one
/// module, for a rule whose findings depend on the target.
pub fn project_on_target(
  target: String,
  toml: String,
  files: List(#(String, String)),
  rules: List(Rule),
) -> testing.Run {
  testing.project([
    #("gleam.toml", "target = \"" <> target <> "\"\n" <> toml),
    ..files
  ])
  |> testing.run(rules)
}

/// Run `rules` over `source`, as `src/app.gleam`, beside a module
/// `variants` with a custom type `T`, of `A(Int)` and `B`, and a record
/// `Named(a: Int, b: Int)`, on both targets, as `project_on_both_targets`
/// does.
pub fn beside_variants(source: String, rules: List(Rule)) -> testing.Run {
  project_on_both_targets(
    "",
    [#("src/app.gleam", source), #("src/variants.gleam", variants)],
    rules,
  )
}

/// A module to run `beside_variants`, whose every function has a `case`
/// the compiler reports, matching on a subject whose variant it knows: a
/// literal, a value built only to match, a variable bound to one, a block
/// whose statements bind or narrow what it gives, or a variable a `case`,
/// `let assert` or `as` narrows. `clauses(matched, missed)` writes each
/// `case`'s clauses, given a pattern the subject's value matches and one
/// it can't; they may read `g`, a constant.
pub fn known_subjects(clauses: fn(String, String) -> String) -> String {
  let a = clauses("A(_)", "B")
  let b = clauses("B", "A(_)")
  let bool = clauses("True", "False")
  "import variants.{type T, A, A as AliasA, B}

pub const g = True

pub fn bool() -> Int {
  case True {
" <> bool <> "
  }
}

pub fn record() -> Int {
  case A(1) {
" <> a <> "
  }
}

pub fn qualified() -> Int {
  case variants.B {
" <> b <> "
  }
}

pub fn qualified_call() -> Int {
  case variants.A(1) {
" <> a <> "
  }
}

pub fn aliased_call() -> Int {
  case AliasA(1) {
" <> a <> "
  }
}

pub fn local_alias() -> Int {
  let make = A
  case make(1) {
" <> a <> "
  }
}

pub fn built() -> Int {
  let r = B
  case r {
" <> b <> "
  }
}

pub fn bound() -> Int {
  let x = True
  case x {
" <> bool <> "
  }
}

pub fn renamed() -> Int {
  let r = A(1)
  let s = r
  case s {
" <> a <> "
  }
}

pub fn block_value() -> Int {
  let r = {
    A(1)
  }
  case r {
" <> a <> "
  }
}

pub fn block_subject() -> Int {
  case { A(1) } {
" <> a <> "
  }
}

pub fn shadowed(r: T) -> Int {
  let _ = r
  case {
    let r = A(1)
    r
  } {
" <> a <> "
  }
}

pub fn asserted_in_block(r: T) -> Int {
  case {
    let assert A(_) = r
    r
  } {
" <> a <> "
  }
}

pub fn tuple_index() -> Int {
  let pair = #(A(1), 0)
  case pair.0 {
" <> a <> "
  }
}

pub fn destructured() -> Int {
  let #(r, _) = #(A(1), 0)
  case r {
" <> a <> "
  }
}

pub fn tuple(x: Bool, n: Int) -> Int {
  case #(x, n) {
" <> clauses("#(True, _)", "#(False, _)") <> "
  }
}

pub fn list(n: Int) -> Int {
  case [n] {
" <> clauses("[_]", "_") <> "
  }
}

pub fn nested(x: Bool) -> Int {
  case x {
    True ->
      case x {
" <> bool <> "
      }
    False -> 0
  }
}

pub fn enclosing(r: T) -> Int {
  case r {
    A(_) ->
      case r {
" <> a <> "
      }
    B -> 0
  }
}

pub fn two_subjects(r: T) -> Int {
  case r, 1 {
    B, _ ->
      case r {
" <> b <> "
      }
    A(_), _ -> 0
  }
}

pub fn echoed(r: T) -> Int {
  case echo r {
    A(_) ->
      case r {
" <> a <> "
      }
    B -> 0
  }
}

pub fn renamed_inside(r: T) -> Int {
  case r {
    A(_) -> {
      let s = r
      case s {
" <> a <> "
      }
    }
    B -> 0
  }
}

pub fn bound_as(r: T) -> Int {
  case r {
    A(_) as y ->
      case y {
" <> a <> "
      }
    B -> 0
  }
}

pub fn asserted(r: T) -> Int {
  let assert A(_) = r
  case r {
" <> a <> "
  }
}

pub fn asserted_echo(r: T) -> Int {
  let assert A(_) = echo r
  case r {
" <> a <> "
  }
}

pub fn asserted_as(r: T) -> Int {
  let assert A(_) as y = r
  case y {
" <> a <> "
  }
}

pub fn closure(r: T) -> Int {
  case r {
    B -> {
      let h = fn() {
        case r {
" <> b <> "
        }
      }
      h()
    }
    A(_) -> 0
  }
}
"
}

const variants =
  "pub type T {
  A(Int)
  B
}

pub type Named {
  Named(a: Int, b: Int)
}
"

// Rules
//
// Rules made for the tests, with the `fixture/` prefix of the fixture
// rules. Most report at the start of the module, where any source has a
// valid span.

/// Reports how many functions the module has once it has been walked.
pub fn count_functions() -> Rule {
  rule.module("fixture/count-functions", title: "Made in a test")
  |> rule.with_context(initial: 0)
  |> rule.on_function(fn(count, _function, _facts) { #(count + 1, []) })
  |> rule.on_module_end(fn(count, _facts) {
    [at_start(int.to_string(count) <> " functions")]
  })
  |> rule.build
}

/// Reports, on the first module it's given, the names of every module in
/// the order its summaries came in.
pub fn module_order() -> Rule {
  rule.project("fixture/module-order", title: "Made in a test")
  |> rule.per_module(facts.module_name)
  |> rule.final(fn(summaries) {
    let names = list.map(summaries, fn(summary) { summary.1 })
    case names {
      [first, ..] -> [#(first, at_start(string.join(names, ", ")))]
      [] -> []
    }
  })
}

/// Reports, on each module it's given, every module it was given, in the
/// order its summaries came in, each as its name followed by
/// ` (not linted)` when it isn't linted. It's built with
/// `rule.whole_project`, so its reports on modules that aren't linted are
/// dropped.
pub fn whole_project_view() -> Rule {
  rule.project("fixture/whole-project-view", title: "Made in a test")
  |> rule.whole_project
  |> view
}

/// Reports as `whole_project_view` does, without `rule.whole_project`.
pub fn project_view() -> Rule {
  rule.project("fixture/project-view", title: "Made in a test")
  |> view
}

fn view(schema: rule.Schema(rule.ProjectForm, Syntax)) -> Rule {
  schema
  |> rule.per_module(facts.is_linted)
  |> rule.final(fn(summaries) {
    let names =
      list.map(summaries, fn(summary) {
        case summary.1 {
          True -> summary.0
          False -> summary.0 <> " (not linted)"
        }
      })
      |> string.join(", ")
    list.map(summaries, fn(summary) { #(summary.0, at_start(names)) })
  })
}

/// Reports each call with what `type_of` answers for it, as
/// `describe_type` gives it.
pub fn typed_calls() -> Rule {
  rule.module("fixture/typed-calls", title: "Made in a test")
  |> rule.typed
  |> rule.with_context(initial: Nil)
  |> rule.on_expression(fn(context, expression, module_facts) {
    case expression {
      glance.Call(location:, ..) -> #(context, [
        rule.report(
          at: location,
          label: describe_type(facts.type_of(module_facts, location)),
        ),
      ])
      _ -> #(context, [])
    }
  })
  |> rule.build
}

/// A module rule that reports what `reports` gives once each module has
/// been walked.
pub fn on_module_end(
  code: String,
  reports: fn(ModuleFacts(Syntax)) -> List(Report),
) -> Rule {
  rule.module(code, title: "Made in a test")
  |> rule.with_context(initial: Nil)
  |> rule.on_module_end(fn(_context, module_facts) { reports(module_facts) })
  |> rule.build
}

/// A typed module rule that reports what `reports` gives once each module
/// has been walked.
pub fn typed_on_module_end(
  code: String,
  reports: fn(ModuleFacts(Typed)) -> List(Report),
) -> Rule {
  rule.module(code, title: "Made in a test")
  |> rule.typed
  |> rule.with_context(initial: Nil)
  |> rule.on_module_end(fn(_context, module_facts) { reports(module_facts) })
  |> rule.build
}

/// A rule with the code `code` that reports nothing.
pub fn named(code: String) -> Rule {
  rule.module(code, title: "Made in a test")
  |> rule.with_context(initial: Nil)
  |> rule.build
}

/// A report at the start of the module, labelled `label`.
pub fn at_start(label: String) -> Report {
  rule.report(at: glance.Span(0, 0), label:)
}

// The command line
//
// What `cli.execute` is given besides the arguments.

/// A working directory at the root of the project in `root`, an absolute
/// path, with standard output not a terminal and `NO_COLOR` unset.
pub fn environment(root: String) -> cli.Environment {
  cli.Environment(
    directory: root,
    root: Ok(root),
    no_color: False,
    terminal: False,
  )
}

/// A clock for `cli.execute` whose n-th reading is
/// `Sample(n * n, Some(n * n * n))`, so loading, linting and the total each
/// cost a different amount, in both counters.
pub fn counting_sample() -> fn() -> stats.Sample {
  counting(fn(n) { Some(n * n * n) })
}

/// A clock for `cli.execute` that counts as `counting_sample` does, but
/// counts no reductions, as on JavaScript.
pub fn counting_clock() -> fn() -> stats.Sample {
  counting(fn(_n) { None })
}

// A clock whose n-th reading is `n * n` milliseconds and `reductions(n)`.
fn counting(reductions: fn(Int) -> Option(Int)) -> fn() -> stats.Sample {
  let readings = new_counter()
  fn() {
    let n = increment(readings)
    stats.Sample(milliseconds: n * n, reductions: reductions(n))
  }
}

// Diagnostics
//
// What a run reported, as text that's short to compare, and the spans its
// locations are compared with.

/// Each diagnostic as its code, then its path and primary label if it has
/// a location.
pub fn describe(diagnostics: List(Diagnostic)) -> List(String) {
  list.map(diagnostics, fn(found) {
    case found.location {
      Some(location) ->
        found.code <> " " <> location.path <> ": " <> location.primary.message
      None -> found.code
    }
  })
}

/// The `grice/unused-ignore` warning about an entry that hid nothing,
/// with `message`, and the hint of that form.
pub fn unused_entry(message: String) -> Diagnostic {
  unused_ignore(message, "Remove the entry, or fix its paths or rules.")
}

/// The `grice/unused-ignore` warning about rules or paths of an entry that
/// hid nothing, with `message`, and the hint of that form.
pub fn unused_parts(message: String) -> Diagnostic {
  unused_ignore(
    message,
    "Fix or remove what hides nothing. An entry needs at least one path and one rule, so remove the entry if nothing else would be left.",
  )
}

fn unused_ignore(message: String, hint: String) -> Diagnostic {
  Diagnostic(
    code: "grice/unused-ignore",
    severity: diagnostic.Warning,
    title: "Unused ignore",
    url: None,
    location: None,
    message: [message],
    hint: Some(hint),
  )
}

/// What `type_of` answered, without `string.inspect`, which prints
/// differently on each target: a named type as `module.Name`, any other
/// type as girard writes it, or why there's no answer.
pub fn describe_type(answer: Result(girard.Type, facts.Unknown)) -> String {
  case answer {
    Ok(girard.Named(module:, name:, ..)) -> module <> "." <> name
    Ok(type_) -> girard.type_to_string(type_)
    Error(unknown) -> describe_unknown(unknown)
  }
}

/// Why a typed query has no answer, without `string.inspect`, such as
/// `Skipped(main)`.
pub fn describe_unknown(unknown: facts.Unknown) -> String {
  case unknown {
    facts.NotRecorded -> "NotRecorded"
    facts.Skipped(definition:) -> "Skipped(" <> definition <> ")"
    facts.Dropped(definition:) -> "Dropped(" <> definition <> ")"
    facts.NotInferred -> "NotInferred"
    facts.Unavailable(modules:) ->
      "Unavailable(" <> string.join(modules, ", ") <> ")"
  }
}

/// The primary label of each diagnostic, which must all have a location.
pub fn labels(diagnostics: List(Diagnostic)) -> List(String) {
  list.map(diagnostics, fn(found) {
    let assert Some(location) = found.location
    location.primary.message
  })
}

/// The span of the first `needle` in `source`, as the syntax tree counts
/// it: bytes on Erlang and UTF-16 code units on JavaScript. It's what a
/// rule gets from the tree and gives to `rule.report` and the type queries.
pub fn glance_span(source: String, needle: String) -> glance.Span {
  let #(start, end) = locate(source, needle, tree_length)
  glance.Span(start:, end:)
}

/// The length of `text` as the syntax tree counts it: bytes on Erlang and
/// UTF-16 code units on JavaScript.
pub fn tree_length(text: String) -> Int {
  line_index.length(text, in: line_index.tree_units())
}

/// The span of the first `needle` in `source`, in bytes, as a diagnostic's
/// on every target.
pub fn span_of(source: String, needle: String) -> diagnostic.Span {
  let #(start, end) = locate(source, needle, string.byte_size)
  Span(start:, end:)
}

/// A warning on `src/app.gleam` at `span`, labelled `label`, as a rule
/// made in a test with the code `code` and no message reports it.
pub fn finding(
  code: String,
  span: diagnostic.Span,
  label: String,
) -> Diagnostic {
  Diagnostic(
    code:,
    severity: diagnostic.Warning,
    title: "Made in a test",
    url: None,
    location: Some(diagnostic.Location(
      path: "src/app.gleam",
      primary: diagnostic.Label(span, label),
      secondary: [],
      fix: None,
    )),
    message: [],
    hint: None,
  )
}

/// A run over a project at `root` whose only module, `src/app.gleam`,
/// holds `source`, which needn't parse, with `diagnostics` as what it
/// found, ready to render.
pub fn run_showing(
  root: String,
  source: String,
  diagnostics: List(Diagnostic),
) -> #(Project, Linted) {
  let project =
    loader.Project(..project("", [#("src/app.gleam", source)], []), root:)
  let assert Ok(linted) = runner.run(project, [])
  #(project, runner.Linted(..linted, diagnostics:))
}

// Where the first `needle` in `source` starts and ends, counted by
// `length`.
fn locate(
  source: String,
  needle: String,
  length: fn(String) -> Int,
) -> #(Int, Int) {
  let assert Ok(#(before, _)) = string.split_once(source, needle)
  let start = length(before)
  #(start, start + length(needle))
}

// Projects on disk
//
// Fixture trees written under `build/fixtures/`, and the paths to them.

/// `path`, relative to the working directory, as an absolute path.
pub fn absolute(path: String) -> String {
  let assert Ok(working) = simplifile.current_directory()
  working <> "/" <> path
}

/// The directory a test named `name` writes its fixture in.
pub fn fixture_directory(name: String) -> String {
  "build/fixtures/" <> name
}

/// Write each `#(path, contents)` under `directory`, creating parent
/// directories as needed, after deleting whatever was there.
pub fn write_fixture(directory: String, files: List(#(String, String))) -> Nil {
  cleanup(directory)
  write_files(directory, files)
}

/// Write each `#(path, contents)` under `directory` as `write_fixture` does,
/// but over whatever is there, deleting nothing: a fixture project keeps
/// its build and its manifest between tests.
pub fn write_files(directory: String, files: List(#(String, String))) -> Nil {
  list.each(files, fn(file) {
    let #(path, contents) = file
    write_file(directory <> "/" <> path, contents)
  })
}

/// Write `files` as `write_fixture` does, then create each `#(link, target)`
/// symbolic link. `link` is relative to `directory`, and `target` is what
/// the link holds, so a relative target is read from the link's own
/// directory.
pub fn write_linked_fixture(
  directory: String,
  files: List(#(String, String)),
  links: List(#(String, String)),
) -> Nil {
  write_fixture(directory, files)
  list.each(links, fn(link) {
    let #(at, target) = link
    let path = directory <> "/" <> at
    create_parent(path)
    let assert Ok(Nil) = simplifile.create_symlink(to: target, from: path)
      as { "can't create the link " <> path }
  })
}

/// Write bytes that aren't UTF-8 at `path`.
pub fn write_not_utf8(path: String) -> Nil {
  write_bytes(path, <<255, 254, 255>>)
}

/// Write `bytes` at `path` as they are, creating parent directories as
/// needed.
pub fn write_bytes(path: String, bytes: BitArray) -> Nil {
  create_parent(path)
  let assert Ok(Nil) = simplifile.write_bits(path, bytes)
    as { "can't write " <> path }
  Nil
}

/// Run `check` with the directory at `path` set to `mode`, a mode that
/// denies listing it, then restore mode `0o755`. `check` is skipped where the
/// directory can still be listed: a process that reads past the mode, as
/// root does, proves nothing.
pub fn with_directory_mode(path: String, mode: Int, check: fn() -> Nil) -> Nil {
  with_mode(path, mode, 0o755, simplifile.read_directory, check)
}

/// Run `check` with the file at `path` set to `mode`, a mode that denies
/// reading it, then restore mode `0o644`. `check` is skipped where the file
/// can still be read: a process that reads past the mode, as root does,
/// proves nothing.
pub fn with_file_mode(path: String, mode: Int, check: fn() -> Nil) -> Nil {
  with_mode(path, mode, 0o644, simplifile.read_bits, check)
}

// Run `check` with `path` set to `mode`, unless `read` still reads it, then
// set it to `restore`.
fn with_mode(
  path: String,
  mode: Int,
  restore: Int,
  read: fn(String) -> Result(a, simplifile.FileError),
  check: fn() -> Nil,
) -> Nil {
  let assert Ok(Nil) = simplifile.set_permissions_octal(path, mode)
    as { "can't change the mode of " <> path }
  case read(path) {
    Error(_) -> check()
    Ok(_) -> Nil
  }
  let assert Ok(Nil) = simplifile.set_permissions_octal(path, restore)
    as { "can't restore the mode of " <> path }
  Nil
}

/// Delete a fixture directory and everything in it.
pub fn cleanup(directory: String) -> Nil {
  // A missing directory is already clean.
  let _ = simplifile.delete(directory)
  Nil
}

fn write_file(path: String, contents: String) -> Nil {
  create_parent(path)
  let assert Ok(Nil) = simplifile.write(path, contents)
    as { "can't write " <> path }
  Nil
}

fn create_parent(path: String) -> Nil {
  let segments = string.split(path, "/")
  let parent =
    segments
    |> list.take(list.length(segments) - 1)
    |> string.join("/")
  let assert Ok(Nil) = simplifile.create_directory_all(parent)
    as { "can't create " <> parent }
  Nil
}

// The runtime
//
// What the tests need from the runtime they run on, the same on both
// targets.

/// The message of the Gleam `panic` that `run` raises, or `Error` when it
/// raises anything else or returns.
@external(erlang, "grice_test_ffi", "panic_message")
@external(javascript, "../grice_test_ffi.mjs", "panic_message")
pub fn panic_message(run: fn() -> a) -> Result(String, Nil)

/// A count that starts at 0. On Erlang, every process adds to the same
/// count.
pub type Counter

/// A new counter, at 0.
@external(erlang, "grice_test_ffi", "new_counter")
@external(javascript, "../grice_test_ffi.mjs", "new_counter")
pub fn new_counter() -> Counter

/// Add one to the counter, and return its new count.
@external(erlang, "grice_test_ffi", "increment")
@external(javascript, "../grice_test_ffi.mjs", "increment")
pub fn increment(counter: Counter) -> Int

/// The counter's count.
@external(erlang, "grice_test_ffi", "count")
@external(javascript, "../grice_test_ffi.mjs", "count")
pub fn count(counter: Counter) -> Int

/// Whether the tests run on Erlang. Elsewhere, such as on JavaScript, they
/// don't.
@external(erlang, "grice_test_ffi", "is_erlang")
pub fn is_erlang() -> Bool {
  False
}

/// The runtime the tests run on, such as `OTP 28` or `Node 24.11.1`.
@external(erlang, "grice_test_ffi", "runtime")
@external(javascript, "../grice_test_ffi.mjs", "runtime")
pub fn runtime() -> String

/// On Erlang, a peak of the memory in use since the previous call, which
/// starts the next span: for each instance of the runtime's memory
/// allocators, the most bytes its blocks held, summed. Instances needn't
/// peak together, so the sum can exceed what they held at any one moment,
/// and it leaves out pooled carriers' blocks, carriers' unused space and
/// memory outside these allocators, so it isn't what the process takes
/// from the system. It compares runs on one setup. `Error` on JavaScript,
/// which doesn't measure it.
@external(erlang, "grice_test_ffi", "peak_memory")
pub fn peak_memory() -> Result(Int, Nil) {
  Error(Nil)
}

// Running gleam
//
// The `gleam` on `PATH`, run as a program, and work done once per runtime,
// such as building a fixture or downloading the corpus.

/// Run the `gleam` on `PATH` with `arguments` in `directory`, and return
/// its exit status, standard output and standard error, or `Error` when
/// there's no `gleam`. On Erlang, standard error is written to
/// `stderr_file`, an absolute path, and read back once the program exits.
@external(erlang, "grice_test_ffi", "run_gleam")
@external(javascript, "../grice_test_ffi.mjs", "run_gleam")
pub fn run_gleam(
  directory: String,
  arguments: List(String),
  stderr_file: String,
) -> Result(#(Int, String, String), String)

/// The absolute path of `build/fixtures/<name>`, for `run_gleam`'s
/// standard error, with its directory created.
pub fn stderr_file(name: String) -> String {
  let path = fixture_directory(name)
  create_parent(path)
  absolute(path)
}

/// Call `f` the first time `once` is called with `key` in this runtime, and
/// do nothing after that.
@external(erlang, "grice_test_ffi", "once")
@external(javascript, "../grice_test_ffi.mjs", "once")
pub fn once(key: String, f: fn() -> Nil) -> Nil
