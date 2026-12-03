//// Tests for the runner, over projects built in memory with
//// `loader.load`, where a test needs what the testing kit doesn't offer: a
//// fixture that doesn't parse, an invalid rule set, a replaced `infer` or
//// the coverage record. What rules report is tested with the kit, in
//// `rules_test`. First which modules rules run on, the lint set or the
//// whole project, then typed runs: queries
//// on modules girard couldn't fully type, when girard runs, a typed run
//// from a project on disk, and the coverage notes. Then where rules run,
//// how diagnostics are sorted and rendered, invalid reports, the checks of
//// the rule set and of the codes `gleam.toml` ignores, what ignores and
//// suppressions hide, and last the ignores that hid nothing. Edge cases
//// use small rules built in the test.

import girard
import glance
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import grice/coverage
import grice/diagnostic.{type Diagnostic, Diagnostic, Label, Location, Span}
import grice/facts
import grice/fixture_rules
import grice/internal/config
import grice/internal/line_index
import grice/internal/loader.{type Project}
import grice/internal/render/human
import grice/internal/runner
import grice/internal/typing.{type ModuleTypes}
import grice/rule.{type Rule}
import grice/support
import simplifile

// Lint set only

pub fn rules_run_on_parsed_lint_set_modules_only_test() {
  let toml = "[tools.grice]\nexclude = [\"src/app/gen/\"]\n"
  let files = [
    #("src/app.gleam", "import app/gen/a\npub fn f() { echo 1 }\n"),
    #("src/app/gen/a.gleam", "pub fn g() { echo 2 }\n"),
    #("src/broken.gleam", "pub fn ("),
  ]
  let project = support.project(toml, files, [])
  assert dict.has_key(project.modules, "app/gen/a")
  let assert Ok(runner.Linted(diagnostics:, ..)) =
    runner.run(project, [
      fixture_rules.no_echo(),
      support.module_order(),
      support.count_functions(),
    ])
  assert support.describe(diagnostics)
    == [
      "fixture/count-functions src/app.gleam: 1 functions",
      "fixture/module-order src/app.gleam: app",
      "fixture/no-echo src/app.gleam: This prints when it runs",
      "grice/parse-error src/broken.gleam: glance didn't expect this",
    ]
}

// The whole project

// A module of each source directory, and a module of `src/` that isn't
// linted, so the whole project is four modules and the lint set two.
const every_directory = [
  #("dev/tool.gleam", "pub fn main() { 1 }\n"),
  #("src/app.gleam", "pub fn main() { 1 }\n"),
  #("src/app/gen/a.gleam", "pub fn g() { 2 }\n"),
  #("test/app_test.gleam", "pub fn main_test() { 1 }\n"),
]

const exclude_gen = "[tools.grice]\nexclude = [\"src/app/gen/\"]\n"

// Each rule reports on every module it's given, the whole-project rule's
// reports on the modules that aren't linted are dropped, and the other
// rule sees the lint set alone, all of it linted.
pub fn a_whole_project_rule_sees_every_module_in_path_order_test() {
  let project = support.whole_project(exclude_gen, every_directory)
  let assert Ok(runner.Linted(diagnostics:, coverage:, ..)) =
    runner.run(project, [support.whole_project_view(), support.project_view()])
  assert support.describe(diagnostics)
    == [
      "fixture/project-view src/app.gleam: app",
      "fixture/whole-project-view src/app.gleam: tool (not linted), app, app/gen/a (not linted), app_test (not linted)",
    ]
  assert coverage.gaps == []
}

// Loaded whole or not, a run with no whole-project rule gives what it gave
// before: only the lint set is seen, every module of it is linted, a type
// of a module only the whole load reads isn't known to be internal, and a
// report on such a module is an invalid report. Beside a whole-project
// rule, the other rules still give the same.
pub fn a_rule_without_the_flag_sees_the_lint_set_test() {
  let files = [
    #("test/app_test.gleam", "@internal\npub type Hidden {\n  Hidden\n}\n"),
    ..list.filter(every_directory, fn(file) { file.0 != "test/app_test.gleam" })
  ]
  let hidden =
    support.on_module_end("fixture/hidden", fn(module_facts) {
      let known =
        facts.is_internal_type(module_facts, module: "app_test", name: "Hidden")
      [support.at_start("Hidden internal: " <> string.inspect(known))]
    })
  let excluded =
    rule.project("fixture/excluded", title: "Made in a test")
    |> rule.per_module(fn(_facts) { Nil })
    |> rule.final(fn(_summaries) {
      [#("app/gen/a", rule.report(at: glance.Span(0, 0), label: "app/gen/a"))]
    })
  let rules = [support.project_view(), support.module_order(), hidden, excluded]
  let assert Ok(lint_set) =
    runner.run(support.project(exclude_gen, files, []), rules)
  let assert Ok(whole) =
    runner.run(support.whole_project(exclude_gen, files), rules)
  let expected = [
    "grice/invalid-report",
    "fixture/hidden src/app.gleam: Hidden internal: False",
    "fixture/module-order src/app.gleam: app",
    "fixture/project-view src/app.gleam: app",
  ]
  assert support.describe(whole.diagnostics) == expected
  assert whole == lint_set
  let assert Ok(mixed) =
    runner.run(support.whole_project(exclude_gen, files), [
      support.whole_project_view(),
      ..rules
    ])
  assert list.filter(support.describe(mixed.diagnostics), fn(found) {
      !string.starts_with(found, "fixture/whole-project-view")
    })
    == expected
}

// A report on a module the rule was given that isn't linted is dropped
// without a word, before its span is checked and before anything could
// hide it; one on a module it wasn't given is an invalid report.
pub fn a_whole_project_rule_report_off_the_lint_set_test() {
  let elsewhere =
    rule.project("fixture/elsewhere", title: "Made in a test")
    |> rule.whole_project
    |> rule.per_module(fn(_facts) { Nil })
    |> rule.final(fn(_summaries) {
      list.map(["app/gen/a", "app_test", "tool", "nowhere", "app"], fn(name) {
        let span = case name {
          "app" | "nowhere" -> glance.Span(0, 0)
          _ -> glance.Span(0, 999)
        }
        #(name, rule.report(at: span, label: name))
      })
    })
  let assert Ok(runner.Linted(diagnostics:, hidden:, ..)) =
    runner.run(support.whole_project(exclude_gen, every_directory), [elsewhere])
  assert support.describe(diagnostics)
    == ["grice/invalid-report", "fixture/elsewhere src/app.gleam: app"]
  assert hidden == 0
  let assert [Diagnostic(message: [message], ..), ..] = diagnostics
  assert string.contains(message, "the module `nowhere`")
}

// A whole-project rule needs a project loaded whole, and no rule runs
// over one loaded for the lint set.
pub fn a_whole_project_rule_needs_the_whole_project_loaded_test() {
  let project = support.project("", every_directory, [])
  let assert Error([problem]) =
    runner.run(project, [support.whole_project_view(), panics_if_run()])
  assert problem.code == "grice/invalid-rule"
  assert problem.message
    == [
      "The rule `fixture/whole-project-view` sees the whole project, but the project was loaded with `grice.load_project`, which reads only the modules to lint and those they import.",
    ]
  assert runner.scope([support.project_view(), support.whole_project_view()])
    == loader.LoadWholeProject
  assert runner.scope([support.project_view()]) == loader.LoadLintSet
}

// A test module that doesn't parse and a foreign source that can't be
// read: the whole-project rule doesn't run, the other rule does, and one
// note and one gap say why, which fails the run only under `--strict`.
// The control, with every file read, runs both.
pub fn an_incomplete_project_skips_whole_project_rules_test() {
  let files = [
    #("src/app.gleam", "pub fn main() { 1 }\n"),
    #("test/app_test.gleam", "pub fn ("),
    #("test/extra\\client.gleam", "pub fn main() { 1 }\n"),
  ]
  let rules = [support.whole_project_view(), support.project_view()]
  let project =
    support.project_with(
      "",
      files,
      [],
      scope: loader.LoadWholeProject,
      unreadable: [
        "src/app_ffi.mjs",
      ],
    )
  let assert Ok(runner.Linted(diagnostics:, coverage:, ..)) =
    runner.run(project, rules)
  assert support.describe(diagnostics)
    == [
      "grice/incomplete-project",
      "fixture/project-view src/app.gleam: app",
    ]
  assert coverage.gaps
    == [
      coverage.IncompleteProject(rules: ["fixture/whole-project-view"], paths: [
        "src/app_ffi.mjs",
        "test/app_test.gleam",
        "test/extra\\client.gleam",
      ]),
    ]
  let assert [Diagnostic(severity:, location: None, message:, hint:, ..), ..] =
    diagnostics
  assert severity == diagnostic.Note
  assert message
    == [
      "The rule `fixture/whole-project-view` sees every module of the project, but grice couldn't read all of it, so it didn't run: `src/app_ffi.mjs` couldn't be read (No such file), `test/app_test.gleam` doesn't parse and `test/extra\\client.gleam` couldn't be included, as grice can't name it as a module. A claim about the whole project can't rest on part of it.",
    ]
  let assert Some(hint) = hint
  assert string.contains(
    hint,
    "Rename each file grice couldn't include to a path that names a module",
  )
  let complete =
    support.whole_project("", [
      #("test/app_test.gleam", "pub fn main_test() { 1 }\n"),
      ..list.take(files, 1)
    ])
  let assert Ok(runner.Linted(diagnostics:, coverage:, ..)) =
    runner.run(complete, rules)
  assert support.describe(diagnostics)
    == [
      "fixture/project-view src/app.gleam: app",
      "fixture/whole-project-view src/app.gleam: app, app_test (not linted)",
    ]
  assert coverage.gaps == []
}

// A linted module that doesn't parse leaves the view incomplete too,
// beside its parse error, and the note names every rule it stopped.
// The skipped rules never run, and girard doesn't type for a typed one.
pub fn a_linted_module_that_doesnt_parse_skips_every_whole_project_rule_test() {
  let skipped =
    rule.project("fixture/whole-project-view", title: "Made in a test")
    |> rule.whole_project
    |> rule.per_module(fn(_facts) { panic as "a skipped rule ran" })
    |> rule.final(fn(_summaries) { panic as "a skipped rule ran" })
  let other =
    rule.project("fixture/other-view", title: "Made in a test")
    |> rule.typed
    |> rule.whole_project
    |> rule.per_module(fn(_facts) { panic as "a skipped rule ran" })
    |> rule.final(fn(_summaries) { panic as "a skipped rule ran" })
  let project =
    support.whole_project("", [
      #("src/app.gleam", "pub fn main() { 1 }\n"),
      #("src/broken.gleam", "pub fn ("),
    ])
  let assert Ok(runner.Linted(diagnostics:, coverage:, ..)) =
    runner.run_with(project, [skipped, other], infer: never_infer)
  assert support.describe(diagnostics)
    == [
      "grice/incomplete-project",
      "grice/parse-error src/broken.gleam: glance didn't expect this",
    ]
  assert coverage.gaps
    == [
      coverage.UnparsedModule("src/broken.gleam"),
      coverage.IncompleteProject(
        rules: ["fixture/whole-project-view", "fixture/other-view"],
        paths: ["src/broken.gleam"],
      ),
    ]
  let assert [Diagnostic(message: [message], ..), ..] = diagnostics
  assert string.starts_with(
    message,
    "The rules `fixture/whole-project-view` and `fixture/other-view` see every module of the project, but grice couldn't read all of it, so they didn't run: `src/broken.gleam` doesn't parse.",
  )
}

// girard types a test module for a typed whole-project rule, and only the
// lint set when the typed rules see only the lint set.
pub fn a_typed_whole_project_rule_gets_types_for_every_module_test() {
  let signatures =
    rule.project("fixture/signatures", title: "Made in a test")
    |> rule.typed
    |> rule.whole_project
    |> rule.per_module(fn(module_facts) {
      let module = facts.module(module_facts)
      list.map(module.functions, fn(function) {
        let name = function.definition.name
        case facts.signature(module_facts, name) {
          Ok(scheme) -> name <> ": " <> girard.type_to_string(scheme.type_)
          Error(unknown) -> name <> ": " <> support.describe_unknown(unknown)
        }
      })
    })
    |> rule.final(fn(summaries) {
      let found = list.flat_map(summaries, fn(summary) { summary.1 })
      [#("app", support.at_start(string.join(found, "; ")))]
    })
  let files = [
    #("src/app.gleam", "pub fn main() { 1 }\n"),
    #("test/app_test.gleam", "pub fn helper() { \"one\" }\n"),
  ]
  let project = support.whole_project("", files)
  let assert Ok(runner.Linted(diagnostics:, ..)) =
    runner.run_with(project, [signatures], infer: fn(project, modules) {
      assert modules == ["app", "app_test"]
      typing.infer(project, typing.resolver(project), modules)
    })
  assert support.labels(diagnostics)
    == ["main: fn() -> Int; helper: fn() -> String"]
  // girard's gaps in a module only the typed whole-project rule saw are
  // gaps too, which `--strict` counts, while the totals stay the lint
  // set's.
  let assert Ok(runner.Linted(diagnostics:, coverage:, ..)) =
    runner.run_with(project, [signatures], infer: fn(project, modules) {
      typing.infer(project, typing.resolver(project), modules)
      |> dict.delete("app_test")
    })
  assert support.describe(diagnostics)
    == [
      "grice/uninferred-module",
      "fixture/signatures src/app.gleam: main: fn() -> Int; helper: NotInferred",
    ]
  assert coverage.types == coverage.Requested(full: 1, partial: 0, none: 0)
  assert coverage.gaps == [coverage.UninferredModule("test/app_test.gleam")]
  let assert Ok(_) =
    runner.run_with(
      project,
      [support.whole_project_view(), support.typed_calls()],
      infer: fn(project, modules) {
        assert modules == ["app"]
        typing.infer(project, typing.resolver(project), modules)
      },
    )
}

// Unknown

pub fn queries_on_a_module_girard_returned_nothing_for_test() {
  let files = [
    #("src/app.gleam", "pub fn main() {\n  1\n}\n"),
    #("src/other.gleam", "pub fn main() {\n  2\n}\n"),
  ]
  let project = support.project("", files, [])
  let assert Ok(linted) =
    runner.run_with(project, [every_query()], infer: fn(project, _modules) {
      typing.infer(project, typing.resolver(project), project.lint_set)
      |> dict.delete("app")
    })
  // The module's rules still run.
  let assert [note, ..reports] = linted.diagnostics
  assert support.describe(reports)
    == [
      "fixture/every-query src/app.gleam: NotInferred NotInferred NotInferred",
      "fixture/every-query src/other.gleam: gleam.Int NotRecorded fn() -> Int",
    ]
  assert note
    == Diagnostic(
      code: "grice/uninferred-module",
      severity: diagnostic.Note,
      title: "Can't infer the types of a module",
      url: None,
      location: None,
      message: [
        "girard, the type inference grice uses, returned no types for the module `app`, at `src/app.gleam`. Rules still ran on it, but typed rules got no answers about it, so they may have missed problems there.",
      ],
      hint: Some(girard_hint),
    )
  assert linted.coverage
    == coverage.Coverage(
      modules: 2,
      parsed: 2,
      types: coverage.Requested(full: 1, partial: 0, none: 1),
      gaps: [coverage.UninferredModule("src/app.gleam")],
    )
}

// `app` uses nothing from `gone`, and its last expression is a reference
// girard did resolve, yet no query on it answers.
pub fn no_query_answers_in_a_module_with_an_unavailable_import_test() {
  let source =
    "import gone\nimport dep/box\n\npub fn main() {\n  box.shout\n}\n"
  let files = [
    #("src/app.gleam", source),
    #("src/other.gleam", "pub fn main() {\n  2\n}\n"),
  ]
  let project = support.project("", files, [#("dep/box", support.box)])
  let assert Ok(app) =
    typing.infer(project, typing.resolver(project), project.lint_set)
    |> dict.get("app")
  assert dict.get(app.resolutions, support.glance_span(source, "box.shout"))
    == Ok(girard.ModuleFn("dep/box", "shout"))
  let assert Ok(linted) = runner.run(project, [every_query()])
  assert support.describe(linted.diagnostics)
    == [
      "fixture/every-query src/app.gleam: Unavailable(gone) Unavailable(gone) Unavailable(gone)",
      "grice/unavailable-import src/app.gleam: girard couldn't use this",
      "fixture/every-query src/other.gleam: gleam.Int NotRecorded fn() -> Int",
    ]
  // It still counts as partial.
  assert linted.coverage
    == coverage.Coverage(
      modules: 2,
      parsed: 2,
      types: coverage.Requested(full: 1, partial: 1, none: 0),
      gaps: [
        coverage.UnavailableImport(
          "src/app.gleam",
          "gone",
          coverage.NoSuchModule,
        ),
      ],
    )
}

// Planning

pub fn an_invalid_rule_set_never_infers_test() {
  let project = support.project("", [#("src/app.gleam", support.discards)], [])
  let assert Error(_) =
    runner.run_with(
      project,
      [fixture_rules.discarded_result(), support.named("Bad")],
      infer: never_infer,
    )
}

pub fn a_run_infers_once_for_every_typed_rule_test() {
  let project =
    support.project(
      "",
      [
        #("src/app.gleam", support.discards),
        #("src/other.gleam", support.queried),
      ],
      [#("dep/box", support.box)],
    )
  let inferences = support.new_counter()
  let assert Ok(_) =
    runner.run_with(
      project,
      [
        fixture_rules.discarded_result(),
        fixture_rules.no_echo(),
        support.typed_calls(),
        every_query(),
        rule.project("fixture/typed-project", title: "Made in a test")
          |> rule.typed
          |> rule.per_module(fn(module_facts) {
            facts.signature(module_facts, "main")
          })
          |> rule.final(fn(_summaries) { [] }),
      ],
      infer: fn(project, _modules) {
        support.increment(inferences)
        typing.infer(project, typing.resolver(project), project.lint_set)
      },
    )
  assert support.count(inferences) == 1
}

// Root
//
// A project on disk whose dependency's modules grice's own build doesn't
// have, so girard can only find them through the project's resolver.

pub fn typed_runs_dont_depend_on_the_working_directory_test() {
  let directory = support.fixture_directory("typed_root")
  support.write_fixture(directory, [
    #("gleam.toml", "name = \"app\"\n"),
    #(
      "manifest.toml",
      "packages = [\n  { name = \"shapes\", version = \"1.0.0\", build_tools = [\"gleam\"], requirements = [], source = \"hex\" },\n]\n",
    ),
    #(
      "build/packages/shapes/src/shapes/square.gleam",
      "pub type Square {\n  Square(Int)\n}\n\npub fn new(size: Int) -> Square {\n  Square(size)\n}\n",
    ),
    #(
      "src/app.gleam",
      "import shapes/square\n\npub fn main() {\n  square.new(2)\n}\n",
    ),
  ])
  let assert Ok(absolute) = simplifile.resolve(directory)
  let runs =
    list.map([directory, absolute], fn(root) {
      let assert Ok(project) = loader.load_project(root, loader.LoadLintSet)
      let assert Ok(linted) = runner.run(project, [support.typed_calls()])
      linted
    })
  support.cleanup(directory)
  let assert [relative_run, absolute_run] = runs
  assert support.describe(relative_run.diagnostics)
    == [
      "fixture/typed-calls src/app.gleam: shapes/square.Square",
    ]
  assert relative_run.coverage
    == coverage.Coverage(
      modules: 1,
      parsed: 1,
      types: coverage.Requested(full: 1, partial: 0, none: 0),
      gaps: [],
    )
  assert absolute_run == relative_run
}

// Coverage

const girard_hint =
  "If `gleam build` accepts this code, it's a gap in girard, the type inference grice uses, so please report it at https://github.com/alvivi/girard/issues."

pub fn untyped_definition_notes_each_skipped_definition_of_the_lint_set_test() {
  let toml = "[tools.grice]\nexclude = [\"src/gen.gleam\"]\n"
  // Text outside ASCII comes before the definition and inside it.
  let skipped = "pub fn skipped() {\n  1 + \"🙂\"\n}"
  let source =
    "import gen\n\n// café 🙂\npub fn main() {\n  gen.typed()\n}\n\n"
    <> skipped
    <> "\n"
  let files = [
    #("src/app.gleam", source),
    // An excluded module's gaps aren't reported.
    #(
      "src/gen.gleam",
      "pub fn typed() {\n  1\n}\n\npub fn untyped() {\n  1 + \"one\"\n}\n",
    ),
  ]
  let linted = run_typed(support.project(toml, files, []))
  assert linted.diagnostics
    == [
      Diagnostic(
        code: "grice/untyped-definition",
        severity: diagnostic.Note,
        title: "Can't infer the types of this definition",
        url: None,
        location: Some(Location(
          path: "src/app.gleam",
          primary: Label(
            support.span_of(source, skipped),
            "girard couldn't type this definition",
          ),
          secondary: [],
          fix: None,
        )),
        message: [
          "girard couldn't type `skipped`: type mismatch: Int vs String. Typed rules get no answers about the code inside it, so they may miss problems there.",
        ],
        hint: Some(girard_hint),
      ),
    ]
  assert linted.coverage
    == coverage.Coverage(
      modules: 1,
      parsed: 1,
      types: coverage.Requested(full: 0, partial: 1, none: 0),
      gaps: [coverage.UntypedDefinition("src/app.gleam", "skipped")],
    )
}

// Each lint-set module reaches one module girard can't use: `direct` and
// `indirect` an excluded module that doesn't parse, `importer` a lint-set
// module that doesn't parse, `nameless` a name no module has, and
// `dependent` a dependency module that doesn't parse, through another one.
const unavailable_files = [
  #("src/broken_linted.gleam", "pub fn ("),
  #(
    "src/dependent.gleam",
    "import dep/outer\n\npub fn main() {\n  outer.value()\n}\n",
  ),
  #("src/direct.gleam", "// café 🙂\nimport gen/broken\n"),
  #("src/gen/broken.gleam", "pub fn fine() {\n  1\n}\npub fn ("),
  #("src/gen/wrapper.gleam", "import gen/broken\n\npub fn value() {\n  2\n}\n"),
  #("src/importer.gleam", "import broken_linted\n"),
  #(
    "src/indirect.gleam",
    "import gen/wrapper\n\npub fn main() {\n  wrapper.value()\n}\n",
  ),
  #("src/nameless.gleam", "import nowhere\n"),
]

const unavailable_dependencies = [
  #("dep/outer", "import dep/inner\n\npub fn value() {\n  3\n}\n"),
  #("dep/inner", "pub const x = 1\npub const y = \"é🙂\" ]"),
]

pub fn unavailable_import_notes_each_module_girard_couldnt_use_test() {
  let toml = "[tools.grice]\nexclude = [\"src/gen/\"]\n"
  let project =
    support.project(toml, unavailable_files, unavailable_dependencies)
  let linted = run_typed(project)
  assert support.describe(linted.diagnostics)
    == [
      "grice/unavailable-import", "grice/unavailable-import",
      "grice/parse-error src/broken_linted.gleam: glance didn't expect this",
      "grice/unavailable-import src/direct.gleam: girard couldn't use this",
      "grice/unavailable-import src/importer.gleam: girard couldn't use this",
      "grice/unavailable-import src/nameless.gleam: girard couldn't use this",
    ]
  assert linted.coverage.modules == 6
  assert linted.coverage.parsed == 5
  assert linted.coverage.types
    == coverage.Requested(full: 0, partial: 5, none: 0)
  assert linted.coverage.gaps
    == [
      coverage.UnparsedModule("src/broken_linted.gleam"),
      coverage.UnavailableImport(
        "src/dependent.gleam",
        "dep/inner",
        coverage.DependencyUnparsable,
      ),
      coverage.UnavailableImport(
        "src/direct.gleam",
        "gen/broken",
        coverage.ProjectModuleUnparsable,
      ),
      coverage.UnavailableImport(
        "src/importer.gleam",
        "broken_linted",
        coverage.ProjectModuleUnparsable,
      ),
      coverage.UnavailableImport(
        "src/indirect.gleam",
        "gen/broken",
        coverage.ProjectModuleUnparsable,
      ),
      coverage.UnavailableImport(
        "src/nameless.gleam",
        "nowhere",
        coverage.NoSuchModule,
      ),
    ]
  let assert [dependent, indirect, _, direct, importer, nameless] =
    linted.diagnostics
  assert dependent
    == Diagnostic(
      code: "grice/unavailable-import",
      severity: diagnostic.Note,
      title: "Can't use the types of an imported module",
      url: None,
      location: None,
      message: [
        "The module `dependent`, at `src/dependent.gleam`, reaches the module `dep/inner` through the modules it imports, and girard, the type inference grice uses, couldn't use it. It's a dependency module, which glance can't parse: it stopped at line 2, column 20 of its source. Types that depend on it may be incomplete, so typed rules get no answers in this module.",
      ],
      hint: Some(
        "If the package builds, glance doesn't support its syntax yet, so please report it to glance.",
      ),
    )
  assert indirect.message
    == [
      "The module `indirect`, at `src/indirect.gleam`, reaches the module `gen/broken` through the modules it imports, and girard, the type inference grice uses, couldn't use it. It's the project module at `src/gen/broken.gleam`, which glance can't parse: it stopped at line 4, column 1. Types that depend on it may be incomplete, so typed rules get no answers in this module.",
    ]
  assert direct
    == Diagnostic(
      code: "grice/unavailable-import",
      severity: diagnostic.Note,
      title: "Can't use the types of an imported module",
      url: None,
      location: Some(Location(
        path: "src/direct.gleam",
        // After the 14 bytes of the module's first line.
        primary: Label(Span(14, 31), "girard couldn't use this"),
        secondary: [],
        fix: None,
      )),
      message: [
        "girard, the type inference grice uses, couldn't use the module `gen/broken`, which this module imports. It's the project module at `src/gen/broken.gleam`, which glance can't parse: it stopped at line 4, column 1. Types that depend on it may be incomplete, so typed rules get no answers in this module.",
      ],
      hint: Some(
        "If `gleam build` accepts `src/gen/broken.gleam`, glance doesn't support its syntax yet, so please report it to glance.",
      ),
    )
  assert importer.message
    == [
      "girard, the type inference grice uses, couldn't use the module `broken_linted`, which this module imports. It's the project module at `src/broken_linted.gleam`, which glance can't parse: it stopped at line 1, column 1. Types that depend on it may be incomplete, so typed rules get no answers in this module.",
    ]
  assert nameless.message
    == [
      "girard, the type inference grice uses, couldn't use the module `nowhere`, which this module imports. No module of the project or of its dependencies has that name. Types that depend on it may be incomplete, so typed rules get no answers in this module.",
    ]
  assert nameless.hint
    == Some(
      "Check the import. If the module belongs to a dependency, `gleam deps download` fetches its sources.",
    )
}

// The compiler rejects an import cycle, but girard is still given both
// modules, and the module it types first can't use the other, which
// parses.
pub fn unavailable_import_notes_a_project_module_girard_couldnt_use_test() {
  let files = [
    #("src/one.gleam", "import two\n"),
    #("src/two.gleam", "import one\n"),
  ]
  let linted = run_typed(support.project("", files, []))
  // `two` is typed first, without `one`, and `one` inherits the entry
  // from `two`'s interface.
  assert linted.coverage.gaps
    == [
      coverage.UnavailableImport(
        "src/one.gleam",
        "one",
        coverage.ProjectModuleUnusable,
      ),
      coverage.UnavailableImport(
        "src/two.gleam",
        "one",
        coverage.ProjectModuleUnusable,
      ),
    ]
  let assert Ok(note) =
    list.find(linted.diagnostics, fn(found) {
      support.describe([found])
      == ["grice/unavailable-import src/two.gleam: girard couldn't use this"]
    })
  assert note.message
    == [
      "girard, the type inference grice uses, couldn't use the module `one`, which this module imports. It's the project module at `src/one.gleam`, which parses, but girard couldn't use it. Types that depend on it may be incomplete, so typed rules get no answers in this module.",
    ]
  assert note.hint == Some(girard_hint)
}

pub fn missing_package_notes_each_package_when_types_are_requested_test() {
  let project =
    loader.Project(
      ..support.project("", [#("src/app.gleam", "")], []),
      missing_dependencies: [
        loader.Package("hexdep", loader.Hex, "build/packages/hexdep"),
        loader.Package("gitdep", loader.Git, "build/packages/gitdep"),
        loader.Package("localdep", loader.Local, "../localdep"),
      ],
    )
  let linted = run_typed(project)
  let download = Some("Run `gleam deps download`.")
  let assert [hex, ..] = linted.diagnostics
  assert hex
    == Diagnostic(
      code: "grice/missing-package",
      severity: diagnostic.Note,
      title: "A dependency's sources are missing",
      url: None,
      location: None,
      message: [
        "The package `hexdep` is in `manifest.toml`, but `build/packages/hexdep/src` isn't a directory, so girard, the type inference grice uses, can't read its modules. Types that come from them may be incomplete.",
      ],
      hint: download,
    )
  assert list.map(linted.diagnostics, fn(found) { found.hint })
    == [
      download,
      download,
      Some(
        "Restore the directory, or fix the path dependency that points to it.",
      ),
    ]
  assert linted.coverage.gaps
    == [
      coverage.MissingPackage("hexdep"),
      coverage.MissingPackage("gitdep"),
      coverage.MissingPackage("localdep"),
    ]
  let assert Ok(syntax_only) = runner.run(project, [fixture_rules.no_echo()])
  assert syntax_only.diagnostics == []
  assert syntax_only.coverage.gaps == []
}

pub fn a_syntax_only_run_never_infers_and_reports_only_parse_errors_test() {
  let files = [
    #("src/broken.gleam", "pub fn ("),
    // girard couldn't type `skipped`, but no rule asked for types.
    #("src/fine.gleam", "pub fn skipped() {\n  1 + \"one\"\n}\n"),
  ]
  let assert Ok(linted) =
    runner.run_with(
      support.project("", files, []),
      [fixture_rules.no_echo(), fixture_rules.duplicate_public_function()],
      infer: never_infer,
    )
  assert support.describe(linted.diagnostics)
    == ["grice/parse-error src/broken.gleam: glance didn't expect this"]
  assert linted.coverage
    == coverage.Coverage(
      modules: 2,
      parsed: 1,
      types: coverage.NotRequested,
      gaps: [
        coverage.UnparsedModule("src/broken.gleam"),
      ],
    )
}

// Parallel work
//
// On Erlang, rules run in worker processes. Elsewhere the map is
// sequential, so these tests are Erlang's only.

@target(erlang)
const two_modules = [
  #("src/one.gleam", "pub fn f() { 1 }\n"),
  #("src/two.gleam", "pub fn g() { 2 }\n"),
]

@target(erlang)
pub fn module_hooks_run_outside_the_calling_process_test() {
  let where_hooks_run =
    support.on_module_end("fixture/where", fn(_facts) {
      [support.at_start(process_label())]
    })
  let ran_in = support.labels(support.run_files(two_modules, [where_hooks_run]))
  assert list.length(ran_in) == 2
  assert !list.contains(ran_in, process_label())
}

@target(erlang)
pub fn project_summaries_run_outside_the_calling_process_test() {
  let where_summaries_run =
    rule.project("fixture/where", title: "Made in a test")
    |> rule.per_module(fn(_facts) { process_label() })
    |> rule.final(fn(summaries) {
      list.map(summaries, fn(summary) {
        #(summary.0, support.at_start(summary.1))
      })
    })
  let ran_in =
    support.labels(support.run_files(two_modules, [where_summaries_run]))
  assert list.length(ran_in) == 2
  assert !list.contains(ran_in, process_label())
}

// Resolution

pub fn diagnostics_come_out_sorted_test() {
  let files = [
    #("src/c.gleam", "pub fn ("),
    #("src/b.gleam", "pub fn f() { 1 }\n"),
    #("src/a.gleam", "pub fn f() { 1 }\n"),
  ]
  let second =
    support.on_module_end("fixture/second", fn(_facts) {
      [
        rule.report(at: glance.Span(10, 12), label: ""),
        rule.report(at: glance.Span(0, 3), label: ""),
        rule.report(at: glance.Span(0, 1), label: ""),
        rule.report(at: glance.Span(99, 99), label: "invalid"),
      ]
    })
  let first =
    support.on_module_end("fixture/first", fn(_facts) {
      [rule.report(at: glance.Span(0, 3), label: "")]
    })
  let positions =
    support.run_files(files, [second, first])
    |> list.map(fn(found: Diagnostic) {
      case found.location {
        Some(location) ->
          location.path
          <> " "
          <> int.to_string(location.primary.span.start)
          <> "-"
          <> int.to_string(location.primary.span.end)
          <> " "
          <> found.code
        None -> found.code
      }
    })
  assert positions
    == [
      "grice/invalid-report", "grice/invalid-report",
      "src/a.gleam 0-1 fixture/second", "src/a.gleam 0-3 fixture/first",
      "src/a.gleam 0-3 fixture/second", "src/a.gleam 10-12 fixture/second",
      "src/b.gleam 0-1 fixture/second", "src/b.gleam 0-3 fixture/first",
      "src/b.gleam 0-3 fixture/second", "src/b.gleam 10-12 fixture/second",
      // glance stops at `pub`, the first token of the broken definition.
      "src/c.gleam 0-3 grice/parse-error",
    ]
}

pub fn resolved_diagnostics_render_like_the_compiler_test() {
  let project = support.project("", [#("src/app.gleam", support.echoes)], [])
  let assert Ok(runner.Linted(diagnostics: [diagnostic, _], ..)) =
    runner.run(project, [fixture_rules.no_echo()])
  let assert Ok(text) =
    human.render(
      [diagnostic],
      loader.sources(project),
      human.Options(colour: False, directory: ""),
    )
  assert text == "warning[fixture/no-echo]: Echo left in the code
  ┌─ src/app.gleam:2:3
  │
2 │   echo 1
  │   ^^^^^^ This prints when it runs

`echo` prints its value each time it runs.

Hint: Remove it once you're done debugging.

"
}

// Invalid reports
//
// Rules report in glance's units, so the positions below are worked out
// from the source in them: `🙂` is four bytes on Erlang and two UTF-16
// code units on JavaScript. Where grice can't turn a span into bytes, the
// message gives the rule's offsets as they are.

// 24 bytes, or 22 code units, with `🙂` from offset 16.
const smiling = "pub fn f() {\n  \"🙂\"\n}\n"

// Bounds, then order, then character boundaries, on both targets: a
// span from inside `🙂` to past the end is out of bounds, and one from
// inside it to an earlier offset is reversed.
pub fn a_report_with_a_bad_primary_span_is_an_invalid_report_test() {
  let face = support.glance_span(smiling, "🙂")
  let end = support.tree_length(smiling)
  let url = "https://example.com/lint#spans"
  let bad_spans =
    support.on_module_end("fixture/spans", fn(_facts) {
      [
        rule.report(at: glance.Span(0, 99), label: "out of bounds"),
        rule.report(at: glance.Span(0, 3), label: "valid sibling"),
        rule.report(at: glance.Span(5, 2), label: "reversed"),
        rule.report(
          at: glance.Span(face.start + 1, face.end),
          label: "inside a character",
        ),
        rule.report(at: glance.Span(face.start + 1, end + 1), label: ""),
        rule.report(at: glance.Span(face.start + 1, 3), label: ""),
      ]
    })
    |> rule.with_url(url)
  let assert [
    out_of_bounds,
    reversed,
    inside,
    inside_past_end,
    inside_before,
    valid,
  ] =
    support.run_files([#("src/app.gleam", smiling)], [
      bad_spans,
      fixture_rules.no_echo(),
    ])
  let #(range, size) = unconverted(0, 99)
  assert out_of_bounds
    == Diagnostic(
      code: "grice/invalid-report",
      severity: diagnostic.Error,
      title: "A rule made an invalid report",
      url: None,
      location: None,
      message: [
        "The rule `fixture/spans` reported a problem in the module `app`, at `src/app.gleam`, with a span that isn't valid for the module's source. grice can't show where it points, so the report is dropped.",
        "The span of the primary label, "
          <> range
          <> ", isn't inside the source, which is "
          <> size
          <> " long.",
      ],
      hint: Some(
        "This is a bug in the rule, so please report it to the rule's author. The other reports of the run are unaffected.",
      ),
    )
  // Before `🙂`, offsets are bytes on both targets.
  assert reversed.message
    == [
      first_paragraph("fixture/spans"),
      "The span of the primary label, from byte 5 to byte 2, starts after it ends.",
    ]
  assert inside.message
    == [
      first_paragraph("fixture/spans"),
      "The span of the primary label, "
        <> unconverted(face.start + 1, face.end).0
        <> ", has an end inside a multi-byte character.",
    ]
  let #(range, size) = unconverted(face.start + 1, end + 1)
  assert inside_past_end.message
    == [
      first_paragraph("fixture/spans"),
      "The span of the primary label, "
        <> range
        <> ", isn't inside the source, which is "
        <> size
        <> " long.",
    ]
  assert inside_before.message
    == [
      first_paragraph("fixture/spans"),
      "The span of the primary label, "
        <> unconverted(face.start + 1, 3).0
        <> ", starts after it ends.",
    ]
  // The rule's URL is its own diagnostics', not grice's errors about it.
  assert support.labels([valid]) == ["valid sibling"]
  assert valid.url == Some(url)
}

pub fn a_report_with_a_bad_secondary_span_is_an_invalid_report_test() {
  let end = support.tree_length(smiling)
  let bad_secondary =
    support.on_module_end("fixture/spans", fn(_facts) {
      [
        rule.report(at: glance.Span(0, 3), label: "")
        |> rule.with_label(at: glance.Span(4, 6), label: "")
        |> rule.with_label(at: glance.Span(end + 6, end + 7), label: ""),
      ]
    })
  let assert [Diagnostic(code: "grice/invalid-report", message:, ..)] =
    support.run_files([#("src/app.gleam", smiling)], [bad_secondary])
  let #(range, size) = unconverted(end + 6, end + 7)
  assert message
    == [
      first_paragraph("fixture/spans"),
      "The span of the secondary label 2, "
        <> range
        <> ", isn't inside the source, which is "
        <> size
        <> " long.",
    ]
}

pub fn a_report_with_several_bad_spans_is_one_invalid_report_test() {
  let bad_spans =
    support.on_module_end("fixture/spans", fn(_facts) {
      [
        rule.report(at: glance.Span(0, 99), label: "")
        |> rule.with_label(at: glance.Span(3, 1), label: ""),
      ]
    })
  let assert [Diagnostic(code: "grice/invalid-report", message:, ..)] =
    support.run_files([#("src/app.gleam", smiling)], [bad_spans])
  let #(range, size) = unconverted(0, 99)
  assert message
    == [
      first_paragraph("fixture/spans"),
      "The span of the primary label, "
        <> range
        <> ", isn't inside the source, which is "
        <> size
        <> " long.",
      "The span of the secondary label 1, from byte 3 to byte 1, starts after it ends.",
    ]
}

// Each span comes out in bytes.
pub fn empty_spans_at_the_end_and_spans_around_characters_are_valid_test() {
  let face = support.glance_span(smiling, "🙂")
  let end = support.tree_length(smiling)
  let edges =
    support.on_module_end("fixture/edges", fn(_facts) {
      [
        rule.report(at: glance.Span(end, end), label: "end")
        |> rule.with_label(at: face, label: "🙂")
        |> rule.with_label(
          at: glance.Span(face.end, face.end),
          label: "after 🙂",
        ),
      ]
    })
  let assert [Diagnostic(location: Some(location), ..)] =
    support.run_files([#("src/app.gleam", smiling)], [edges])
  let bytes = string.byte_size(smiling)
  let face = support.span_of(smiling, "🙂")
  assert location.primary == Label(Span(bytes, bytes), "end")
  assert location.secondary
    == [Label(face, "🙂"), Label(Span(face.end, face.end), "after 🙂")]
}

pub fn a_project_rule_report_on_an_unlinted_module_is_an_invalid_report_test() {
  let toml = "[tools.grice]\nexclude = [\"src/app/gen/\"]\n"
  let files = [
    #("src/app.gleam", "import app/gen/a\nimport broken\n"),
    #("src/app/gen/a.gleam", ""),
    #("src/broken.gleam", "pub fn ("),
  ]
  let elsewhere =
    rule.project("fixture/elsewhere", title: "Made in a test")
    |> rule.per_module(fn(_facts) { Nil })
    |> rule.final(fn(_summaries) {
      list.map(["app/gen/a", "broken", "nowhere", "app"], fn(name) {
        #(name, rule.report(at: glance.Span(0, 0), label: name))
      })
    })
  let diagnostics = support.run_files_with(toml, files, [elsewhere])
  assert support.describe(diagnostics)
    == [
      "grice/invalid-report",
      "grice/invalid-report",
      "grice/invalid-report",
      "fixture/elsewhere src/app.gleam: app",
      "grice/parse-error src/broken.gleam: glance didn't expect this",
    ]
  let assert [Diagnostic(message:, ..), ..] = diagnostics
  assert message
    == [
      "The project rule `fixture/elsewhere` reported a problem in the module `app/gen/a`, which isn't one of the modules this run linted: it isn't in the lint set, doesn't parse, or isn't a module of the project. The report is dropped.",
    ]
}

// Spans after text outside ASCII
//
// A parse error and a definition-scoped ignore after text outside ASCII
// give byte spans on both targets, where glance counts UTF-16 code units
// on JavaScript. The coverage notes and suppressions are checked in bytes
// in their fixtures above, and reports on each kind of node in
// `glance_spans_test`.

pub fn a_parse_error_after_text_outside_ascii_is_bytes_test() {
  let source = "// café 🙂\npub fn main() { \"é\" ] }\n"
  let assert [
    Diagnostic(code: "grice/parse-error", location: Some(location), ..),
  ] = support.run_files([#("src/app.gleam", source)], [])
  assert location.primary
    == Label(support.span_of(source, "]"), "glance didn't expect this")
}

// The 16 `🙂` before `render_page` put its `echo` 32 bytes later than its
// code units, past where the function ends in code units, so on
// JavaScript the ignore hides it only if the function's span is turned
// into bytes.
pub fn an_ignore_of_a_definition_after_text_outside_ascii_test() {
  let toml =
    "[[tools.grice.ignore]]
paths = [\"src/app.gleam\"]
definitions = [\"render_*\"]
rules = [\"fixture/no-echo\"]
reason = \"why\"
"
  let source =
    "pub const greeting = \"🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂\"

pub fn render_page() { echo 1 }

pub fn main() { echo 2 }
"
  assert support.run_files_with(toml, [#("src/app.gleam", source)], [
      fixture_rules.no_echo(),
    ])
    == [echo_diagnostic(support.span_of(source, "echo 2"))]
}

// The rule set

pub fn rule_codes_follow_one_syntax_test() {
  let accepted = [
    "my_app/no-echo", "a/b", "app2/rule9", "my_app_2/no-io-in-view", "app/b1-2c",
    "app_/x",
  ]
  let rejected = [
    // Leading or trailing text.
    "!my_app/no-echo", "my_app/no-echo!", "my_app/no-echo ", " my_app/no-echo",
    // A missing or a second slash.
    "my_app", "my_app/no/echo", "/no-echo", "my_app/", "",
    // Uppercase and whitespace.
    "My_app/no-echo", "my_app/No-echo", "my app/no-echo", "my_app/no echo",
    // An underscore in the name, and starting with a digit.
    "my_app/no_echo", "1app/no-echo", "_app/no-echo", "my_app/1-echo",
    // Leading, trailing or doubled hyphens.
    "my_app/-no-echo", "my_app/no-echo-", "my_app/no--echo", "my-app/no-echo",
  ]
  assert list.filter(accepted, is_rejected) == []
  assert list.filter(rejected, fn(code) { !is_rejected(code) }) == []
  let assert Error([diagnostic]) =
    check_rules([support.named("my_app/no echo")])
  assert diagnostic
    == Diagnostic(
      code: "grice/invalid-rule",
      severity: diagnostic.Error,
      title: "Invalid rule code",
      url: None,
      location: None,
      message: [
        "A rule has the code \"my_app/no echo\", which isn't a valid rule code. Codes name rules in `gleam.toml`, so they follow a fixed syntax.",
      ],
      hint: Some(
        "A rule code is a package-style prefix, a slash and a kebab-case name, such as `my_app/no-io-in-view`. The prefix is a lowercase letter followed by lowercase letters, digits and underscores, and the name is words of lowercase letters and digits joined by single hyphens, starting with a letter.",
      ),
    )
}

pub fn rule_set_problems_are_reported_together_and_nothing_runs_test() {
  let untitled =
    rule.module("fixture/untitled", title: "")
    |> rule.with_context(initial: Nil)
    |> rule.build
  let assert Error(problems) =
    check_rules([
      fixture_rules.no_echo(),
      support.named("fixture/twice"),
      support.named("grice/thing"),
      untitled,
      support.named("fixture/twice"),
      support.named("Bad"),
      support.named("fixture/twice"),
    ])
  assert list.map(problems, fn(problem) { #(problem.code, problem.title) })
    == [
      #("grice/invalid-rule", "Reserved rule code"),
      #("grice/invalid-rule", "Rule without a title"),
      #("grice/invalid-rule", "Invalid rule code"),
      #("grice/invalid-rule", "Rule code used more than once"),
    ]
  let assert [reserved, no_title, _, repeated] = problems
  assert reserved.message
    == [
      "A rule has the code `grice/thing`, but the `grice/` prefix is reserved for grice's own diagnostics.",
    ]
  assert reserved.hint
    == Some("Use your package's name as the prefix, such as `my_app/thing`.")
  assert no_title.message
    == [
      "The rule `fixture/untitled` has an empty title. The title is the one-line summary printed with each of the rule's diagnostics.",
    ]
  assert repeated.message
    == [
      "3 rules have the code `fixture/twice`. Ignores name rules by their code, so each code must belong to one rule.",
    ]
}

// Ignored codes

pub fn an_ignored_code_must_name_a_rule_of_the_run_test() {
  let toml =
    "[[tools.grice.ignore]]\npaths = [\"test/**\"]\nrules = [\"fixture/no-echo\", \"fixture/no-ecko\"]\nreason = \"r\"\n"
  let assert Error([diagnostic]) =
    runner.run(support.project(toml, [#("src/app.gleam", "")], []), [
      fixture_rules.no_echo(),
    ])
  assert diagnostic
    == config.diagnostic(
      title: "Unknown rule in `gleam.toml`",
      message: "`rules` in entry 1 of `tools.grice.ignore` in `gleam.toml` names the rule `fixture/no-ecko`, but no rule of this run has that code. An ignore that names no rule silences nothing, so it's most likely a typo or a rule that was removed.",
      hint: Some(
        "Did you mean `fixture/no-echo`? Fix the code, or remove it from the list.",
      ),
    )
}

// The hint suggests a rule of the run close to the code, as above, but not
// one whose own code isn't valid, since the codes are checked before the
// rule set is.
pub fn an_unknown_ignored_code_suggests_a_rule_of_the_run_test() {
  let hint = fn(code, rules) {
    let toml = ignore(["src/**"], [code], "r")
    let assert Error(problems) =
      runner.run(support.project(toml, [#("src/app.gleam", "")], []), rules)
    let assert [found] =
      list.filter(problems, fn(problem) {
        problem.title == "Unknown rule in `gleam.toml`"
      })
    found.hint
  }
  let fix = "Fix the code, or remove it from the list."
  assert hint("fixture/missing", [fixture_rules.no_echo()]) == Some(fix)
  assert hint("fixture/no-echo", [support.named("fixture/no_echo")])
    == Some(fix)
  // Nor one of grice's own codes, which the rule set may also have.
  assert hint("gricf/no-echo", [support.named("grice/no-echo")]) == Some(fix)
}

pub fn grice_codes_cant_be_ignored_test() {
  let toml =
    "[[tools.grice.ignore]]\npaths = [\"src/**\"]\nrules = [\"grice/parse-error\"]\nreason = \"r\"\n"
  let assert Error([diagnostic]) =
    runner.run(support.project(toml, [#("src/app.gleam", "")], []), [
      fixture_rules.no_echo(),
    ])
  assert diagnostic
    == config.diagnostic(
      title: "grice's own diagnostics can't be ignored",
      message: "`rules` in entry 1 of `tools.grice.ignore` in `gleam.toml` names `grice/parse-error`, one of grice's own diagnostics rather than a rule. Those report on the run itself, such as code grice couldn't read or configuration it couldn't use, so they can't be ignored.",
      hint: Some(
        "Remove the code from the list, and fix what it reports instead.",
      ),
    )
}

pub fn rule_set_and_ignore_problems_are_reported_together_test() {
  let toml =
    "[[tools.grice.ignore]]
paths = [\"src/**\"]
rules = [\"grice/invalid-rule\", \"fixture/missing\"]
reason = \"r\"

[[tools.grice.ignore]]
paths = [\"dev/**\"]
rules = [\"fixture/no-echo\"]
reason = \"r\"
"
  let assert Error(problems) =
    runner.run(support.project(toml, [#("src/app.gleam", "")], []), [
      fixture_rules.no_echo(),
      support.named("fixture/broken_name"),
      panics_if_run(),
    ])
  assert list.map(problems, fn(problem) { problem.title })
    == [
      "Invalid rule code",
      "grice's own diagnostics can't be ignored",
      "Unknown rule in `gleam.toml`",
    ]
}

// Ignores and suppressions

pub fn suppressions_hide_module_and_project_rule_diagnostics_test() {
  let files = [
    #(
      "src/one.gleam",
      "pub fn main() {
  // grice-ignore fixture/no-echo: Printing is the point.
  echo 1
  echo 2
}

// grice-ignore fixture/duplicate-public-function: Both are entry points.
pub fn shared() { 1 }
",
    ),
    #("src/two.gleam", "pub fn shared() { 2 }\n"),
  ]
  let rules = [
    fixture_rules.no_echo(),
    fixture_rules.duplicate_public_function(),
  ]
  assert support.describe(support.run_files(files, rules))
    == [
      "fixture/no-echo src/one.gleam: This prints when it runs",
      "fixture/duplicate-public-function src/two.gleam: `one` also defines `shared`",
    ]
}

// A rule's severity doesn't change what can hide its diagnostics: a
// suppression in `src/app.gleam` and an ignore of `src/ignored.gleam`
// leave nothing, not even an unused suppression, at every severity.
pub fn suppressions_and_ignores_hide_rules_of_every_severity_test() {
  let toml =
    "[[tools.grice.ignore]]
paths = [\"src/ignored.gleam\"]
rules = [\"fixture/no-echo\"]
reason = \"why\"
"
  let files = [
    #(
      "src/app.gleam",
      "pub fn main() {\n  // grice-ignore fixture/no-echo: why\n  echo 1\n}\n",
    ),
    #("src/ignored.gleam", "pub fn main() { echo 2 }\n"),
  ]
  let left =
    list.filter(
      [diagnostic.Error, diagnostic.Warning, diagnostic.Note],
      fn(severity) {
        let rules = [fixture_rules.no_echo() |> rule.with_severity(severity)]
        support.run_files_with(toml, files, rules) != []
      },
    )
  assert left == []
}

// The ignore of `src/ignored.gleam` hides two diagnostics and the
// suppression one; the warning about the unused suppression isn't counted.
pub fn a_run_counts_what_ignores_and_suppressions_hid_test() {
  let toml =
    "[[tools.grice.ignore]]
paths = [\"src/ignored.gleam\"]
rules = [\"fixture/no-echo\"]
reason = \"why\"
"
  let files = [
    #(
      "src/app.gleam",
      "pub fn main() {\n  // grice-ignore fixture/no-echo: why\n  echo 1\n  // grice-ignore fixture/no-echo: why\n}\n",
    ),
    #("src/ignored.gleam", "pub fn main() {\n  echo 2\n  echo 3\n}\n"),
  ]
  let project = support.project(toml, files, [])
  let assert Ok(runner.Linted(diagnostics: [unused], hidden:, ..)) =
    runner.run(project, [fixture_rules.no_echo()])
  assert unused.code == "grice/unused-suppression"
  assert hidden == 3
}

// The first suppression hides the `echo` on the next line of code, past a
// documentation comment. The comment after `echo 2` follows code on its
// line, and the last one has no code after it but the closing brace,
// where nothing is reported. Every span is bytes, after text outside
// ASCII.
pub fn suppression_warnings_render_in_a_crlf_file_with_non_ascii_text_test() {
  let source =
    "pub fn main() {\r\n  // grice-ignore fixture/no-echo: café 🙂\r\n  /// naïve, ünïcödé 🙂\r\n  echo \"é🙂\"\r\n  echo 2 // grice-ignore fixture/no-echo: après\r\n  // grice-ignore fixture/no-echo: fin ✓\r\n}\r\n"
  let project = support.project("", [#("src/app.gleam", source)], [])
  let assert Ok(runner.Linted(diagnostics: [kept, misplaced, unused], ..)) =
    runner.run(project, [fixture_rules.no_echo()])
  assert kept == echo_diagnostic(support.span_of(source, "echo 2"))
  let assert Some(location) = misplaced.location
  assert location.primary.span
    == support.span_of(source, "// grice-ignore fixture/no-echo: après")
  let sources = dict.from_list([#("src/app.gleam", line_index.new(source))])
  let assert Ok(text) =
    human.render(
      [misplaced, unused],
      sources,
      human.Options(colour: False, directory: ""),
    )
  assert text == "warning[grice/invalid-suppression]: Invalid suppression
  ┌─ src/app.gleam:5:10
  │
5 │   echo 2 // grice-ignore fixture/no-echo: après
  │          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ This comes after code

A `grice-ignore` comment must be alone on its line, and a
`grice-ignore-file` comment must come before the module's first line of
code, but this one comes after code. It hides nothing.

Hint: Write `// grice-ignore <rule code>: <reason>` on its own line, above
the code it covers, or `// grice-ignore-file <rule code>: <reason>` before
the module's first line of code to cover the whole module.

warning[grice/unused-suppression]: Unused suppression
  ┌─ src/app.gleam:6:3
  │
6 │   // grice-ignore fixture/no-echo: fin ✓
  │   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ This hides nothing

This suppression hides nothing: no diagnostic of the rule `fixture/no-echo`
is left to hide on line 7, the next line of code.

Hint: Fix the suppression, or remove it. Write
`// grice-ignore <rule code>: <reason>` on its own line, above the code it
covers, or `// grice-ignore-file <rule code>: <reason>` before the module's
first line of code to cover the whole module.

"
}

// The suppression inside the JavaScript function has no reason. The one
// above its attribute is read on both targets, and the file suppression
// comes after that function, which is code on both targets too.
const target_suppressions =
  "// grice-ignore fixture/no-echo: Above the attribute.
@target(javascript)
pub fn javascript() {
  // grice-ignore-file fixture/no-echo
  1
}
// grice-ignore-file fixture/no-echo: After a definition.
pub fn main() { 1 }
"

pub fn suppressions_follow_the_target_view_test() {
  let suppressions = fn(toml) {
    support.run_files_with(toml, [#("src/app.gleam", target_suppressions)], [
      fixture_rules.no_echo(),
    ])
    |> support.describe
  }
  let unused = "grice/unused-suppression src/app.gleam: This hides nothing"
  let after_code =
    "grice/invalid-suppression src/app.gleam: This comes after code"
  assert suppressions("target = \"erlang\"\n") == [unused, after_code]
  assert suppressions("target = \"javascript\"\n")
    == [
      unused,
      "grice/invalid-suppression src/app.gleam: This gives no reason",
      after_code,
    ]
  let turned_off =
    "grice/invalid-suppression src/app.gleam: grice doesn't read this"
  assert suppressions(
      "target = \"erlang\"\n[tools.grice]\nsuppression_comments = false\n",
    )
    == [turned_off, turned_off]
}

pub fn ignores_and_suppressions_never_hide_grices_own_diagnostics_test() {
  let toml =
    "[[tools.grice.ignore]]
paths = [\"**\"]
rules = [\"fixture/no-echo\", \"fixture/spans\"]
reason = \"why\"
"
  let files = [
    #(
      "src/app.gleam",
      "// grice-ignore-file fixture/no-echo: why\npub fn main() { echo 1 }\n",
    ),
    #("src/broken.gleam", "// grice-ignore-file fixture/no-echo: why\npub fn ("),
  ]
  let bad_span =
    support.on_module_end("fixture/spans", fn(_facts) {
      [rule.report(at: glance.Span(0, 999), label: "out of bounds")]
    })
  assert support.describe(
      support.run_files_with(toml, files, [fixture_rules.no_echo(), bad_span]),
    )
    == [
      "grice/invalid-report",
      "grice/unused-suppression src/app.gleam: This hides nothing",
      "grice/parse-error src/broken.gleam: glance didn't expect this",
    ]
}

// Unused ignores
//
// An entry, or a rule or path of one, that hid nothing is a
// `grice/unused-ignore` warning, unless the run couldn't tell. Each
// warning's message and hint are asserted whole.

const echo_main = "pub fn main() { echo 1 }\n"

const quiet_main = "pub fn main() { 1 }\n"

// `src/app/gen/a.gleam` is loaded, since a linted module imports it, but
// it isn't linted, so no rule reports there and the path matches no file
// grice lints.
pub fn a_path_that_matches_only_a_loaded_file_matches_no_linted_file_test() {
  let toml =
    "[tools.grice]\nexclude = [\"src/app/gen/\"]\n\n"
    <> ignore(["src/app/gen/a.gleam"], ["fixture/no-echo"], "Generated code.")
  let files = [
    #("src/app.gleam", "import app/gen/a\npub fn main() { a.main() }\n"),
    #("src/app/gen/a.gleam", echo_main),
  ]
  let project = support.project(toml, files, [])
  assert dict.has_key(project.modules, "app/gen/a")
  let assert Ok(runner.Linted(diagnostics:, ..)) =
    runner.run(project, [fixture_rules.no_echo()])
  assert diagnostics
    == [
      support.unused_entry(
        "Entry 1 of `tools.grice.ignore` in `gleam.toml` hides nothing: no diagnostic of its rules was left to hide in the files its paths match. Its path `src/app/gen/a.gleam` matches no file grice lints. Its reason: \"Generated code.\"",
      ),
    ]
}

// Both entries hide the one finding, and both paths of the first match
// it, so each is used, and it counts once.
pub fn a_finding_hidden_by_several_ignores_uses_each_of_them_test() {
  let toml =
    ignore(["src/**", "src/app.gleam"], ["fixture/no-echo"], "One.")
    <> "\n"
    <> ignore(["src/app.gleam"], ["fixture/no-echo"], "Two.")
  let project = support.project(toml, [#("src/app.gleam", echo_main)], [])
  let assert Ok(runner.Linted(diagnostics:, hidden:, ..)) =
    runner.run(project, [fixture_rules.no_echo()])
  assert diagnostics == []
  assert hidden == 1
}

pub fn an_ignore_whose_definitions_match_nothing_is_reported_whole_test() {
  let toml =
    "[[tools.grice.ignore]]
paths = [\"src/app.gleam\"]
definitions = [\"render_*\"]
rules = [\"fixture/no-echo\"]
reason = \"The views print.\"
"
  assert support.run_files_with(toml, [#("src/app.gleam", echo_main)], [
      fixture_rules.no_echo(),
    ])
    == [
      support.unused_entry(
        "Entry 1 of `tools.grice.ignore` in `gleam.toml` hides nothing: no diagnostic of its rules was left to hide in the files its paths match. Its reason: \"The views print.\"",
      ),
      echo_diagnostic(support.span_of(echo_main, "echo 1")),
    ]
}

// The ignore applies first, so the suppression is left with nothing to
// hide, as before.
pub fn an_ignore_and_a_suppression_of_one_finding_test() {
  let toml =
    ignore(["src/app.gleam"], ["fixture/no-echo"], "Printing is the point.")
  let source =
    "pub fn main() {\n  // grice-ignore fixture/no-echo: why\n  echo 1\n}\n"
  assert support.describe(
      support.run_files_with(toml, [#("src/app.gleam", source)], [
        fixture_rules.no_echo(),
      ]),
    )
    == ["grice/unused-suppression src/app.gleam: This hides nothing"]
}

// The test module doesn't parse, so the whole-project rule doesn't run,
// while the lint set is whole. Entry 1 names only its module rule, entry
// 2 nothing, since its path matches a linted file where the rule might
// have reported, and entry 3 its path, which no rule could have used.
pub fn an_ignore_of_a_rule_that_didnt_run_names_what_was_assessed_test() {
  let skipped = "fixture/whole-project-view"
  let toml =
    ignore(["src/app.gleam"], [skipped, "fixture/no-echo"], "One.")
    <> "\n"
    <> ignore(["src/app.gleam"], [skipped], "Two.")
    <> "\n"
    <> ignore(["src/old/**"], [skipped], "Three.")
  let files = [
    #("src/app.gleam", quiet_main),
    #("test/app_test.gleam", "pub fn ("),
  ]
  let assert Ok(runner.Linted(diagnostics: [note, ..unused], ..)) =
    runner.run(support.whole_project(toml, files), [
      support.whole_project_view(),
      fixture_rules.no_echo(),
    ])
  assert note.code == "grice/incomplete-project"
  assert unused
    == [
      support.unused_parts(
        "In entry 1 of `tools.grice.ignore` in `gleam.toml`, the rule `fixture/no-echo` hides nothing. Its reason: \"One.\"",
      ),
      support.unused_parts(
        "In entry 3 of `tools.grice.ignore` in `gleam.toml`, the path `src/old/**` matches no file grice lints. Its reason: \"Three.\"",
      ),
    ]
}

// The project rule reports in `app` only when it sees `helper`. With
// `helper` not parsing, it doesn't, and its ignore would look unused, so
// no ignore is checked; the other ignore still hides the `echo`.
pub fn no_ignore_is_checked_when_a_linted_module_doesnt_parse_test() {
  let needs_helper =
    rule.project("fixture/needs-helper", title: "Made in a test")
    |> rule.per_module(facts.module_name)
    |> rule.final(fn(summaries) {
      case list.any(summaries, fn(summary) { summary.1 == "helper" }) {
        True -> [#("app", support.at_start("helper seen"))]
        False -> []
      }
    })
  let toml =
    ignore(["src/app.gleam"], ["fixture/needs-helper"], "One.")
    <> "\n"
    <> ignore(["src/app.gleam"], ["fixture/no-echo"], "Two.")
  let run = fn(helper) {
    let files = [#("src/app.gleam", echo_main), #("src/helper.gleam", helper)]
    let assert Ok(runner.Linted(diagnostics:, hidden:, ..)) =
      runner.run(support.project(toml, files, []), [
        needs_helper,
        fixture_rules.no_echo(),
      ])
    #(support.describe(diagnostics), hidden)
  }
  assert run("pub fn help() { 1 }\n") == #([], 2)
  assert run("pub fn (")
    == #(["grice/parse-error src/helper.gleam: glance didn't expect this"], 1)
}

// Entry 1 hides the typed rule's report, entry 2 is stale for it, and
// entry 3 is stale for a syntax rule. Without the dependency, girard can't
// type `app`, so the typed rule stays silent and isn't assessed.
pub fn a_typed_rule_isnt_assessed_in_a_run_with_a_type_gap_test() {
  let typed =
    support.typed_on_module_end("fixture/typed", fn(module_facts) {
      case facts.signature(module_facts, "main") {
        Ok(_scheme) -> [support.at_start("typed")]
        Error(_unknown) -> []
      }
    })
  let toml = ignore(["src/app.gleam"], ["fixture/typed"], "One.") <> "
[[tools.grice.ignore]]
paths = [\"src/app.gleam\"]
definitions = [\"render_*\"]
rules = [\"fixture/typed\"]
reason = \"Two.\"

" <> ignore(["src/app.gleam"], ["fixture/no-echo"], "Three.")
  let files = [
    #("src/app.gleam", "import dep/box\n\npub fn main() {\n  box.shout\n}\n"),
  ]
  let unused = fn(dependencies) {
    let assert Ok(runner.Linted(diagnostics:, ..)) =
      runner.run(support.project(toml, files, dependencies), [
        typed,
        fixture_rules.no_echo(),
      ])
    list.filter(diagnostics, fn(found) { found.code == "grice/unused-ignore" })
  }
  let entry_2 =
    support.unused_entry(
      "Entry 2 of `tools.grice.ignore` in `gleam.toml` hides nothing: no diagnostic of its rules was left to hide in the files its paths match. Its reason: \"Two.\"",
    )
  let entry_3 =
    support.unused_entry(
      "Entry 3 of `tools.grice.ignore` in `gleam.toml` hides nothing: no diagnostic of its rules was left to hide in the files its paths match. Its reason: \"Three.\"",
    )
  assert unused([#("dep/box", support.box)]) == [entry_2, entry_3]
  assert unused([]) == [entry_3]
}

// A report with a bad span becomes an invalid report, which no ignore can
// hide, so no ignore is checked. With the span fixed, the ignore hides
// the report.
pub fn no_ignore_is_checked_in_a_run_with_an_invalid_report_test() {
  let toml = ignore(["src/app.gleam"], ["fixture/spans"], "Made in a test.")
  let run = fn(secondary) {
    let spans =
      support.on_module_end("fixture/spans", fn(_facts) {
        [
          support.at_start("primary")
          |> rule.with_label(at: secondary, label: "secondary"),
        ]
      })
    let assert Ok(runner.Linted(diagnostics:, hidden:, ..)) =
      runner.run(support.project(toml, [#("src/app.gleam", quiet_main)], []), [
        spans,
      ])
    #(support.describe(diagnostics), hidden)
  }
  assert run(glance.Span(0, 999)) == #(["grice/invalid-report"], 0)
  assert run(glance.Span(0, 0)) == #([], 1)
}

// One warning per entry, in the order of the entries. Entry 1 hid the
// `echo` with one rule and one path: the others are named in its order,
// together where neighbours have the same problem. Entry 2 hid nothing.
pub fn unused_ignores_are_reported_in_entry_order_test() {
  let toml =
    ignore(
      ["src/app.gleam", "src/old/**", "src/other.gleam", "src/gone.gleam"],
      ["fixture/no-echo", "fixture/quiet", "fixture/silent"],
      "One.",
    )
    <> "\n"
    <> ignore(
      ["src/other.gleam", "src/old/**", "src/gone.gleam"],
      ["fixture/no-echo"],
      "Two.",
    )
  let files = [
    #("src/app.gleam", echo_main),
    #("src/other.gleam", quiet_main),
  ]
  assert support.run_files_with(toml, files, [
      fixture_rules.no_echo(),
      support.named("fixture/quiet"),
      support.named("fixture/silent"),
    ])
    == [
      support.unused_parts(
        "In entry 1 of `tools.grice.ignore` in `gleam.toml`, the rules `fixture/quiet` and `fixture/silent` hide nothing, the path `src/old/**` matches no file grice lints, the path `src/other.gleam` hides nothing, and the path `src/gone.gleam` matches no file grice lints. Its reason: \"One.\"",
      ),
      support.unused_entry(
        "Entry 2 of `tools.grice.ignore` in `gleam.toml` hides nothing: no diagnostic of its rules was left to hide in the files its paths match. Its paths `src/old/**` and `src/gone.gleam` match no file grice lints. Its reason: \"Two.\"",
      ),
    ]
}

// Rules made in the tests

// Reports, on each module, what `type_of` and `resolution_of` answer for
// the last expression of `main`, and what `signature` answers for `main`.
fn every_query() -> Rule {
  use module_facts <- support.typed_on_module_end("fixture/every-query")
  let assert Ok(main) =
    list.find(facts.module(module_facts).functions, fn(function) {
      function.definition.name == "main"
    })
  let assert Ok(glance.Expression(last)) = list.last(main.definition.body)
  let resolution = case facts.resolution_of(module_facts, last.location) {
    Ok(_resolution) -> "Resolved"
    Error(unknown) -> support.describe_unknown(unknown)
  }
  let signature = case facts.signature(module_facts, "main") {
    Ok(scheme) -> girard.type_to_string(scheme.type_)
    Error(unknown) -> support.describe_unknown(unknown)
  }
  [
    support.at_start(
      [
        support.describe_type(facts.type_of(module_facts, last.location)),
        resolution,
        signature,
      ]
      |> string.join(" "),
    ),
  ]
}

// The run of a typed rule that reports nothing on the modules it's used on
// here.
fn run_typed(project: Project) -> runner.Linted {
  let assert Ok(linted) =
    runner.run(project, [fixture_rules.discarded_result()])
  linted
}

// An inference function that fails the test when it's called.
fn never_infer(
  _project: Project,
  _modules: List(String),
) -> Dict(String, ModuleTypes) {
  panic as "girard ran although no rule needs types"
}

fn panics_if_run() -> Rule {
  use _facts <- support.on_module_end("fixture/panics-if-run")
  panic as "a rule ran although the rule set is invalid"
}

// The process that calls it, as a label.
@target(erlang)
fn process_label() -> String {
  string.inspect(self_pid())
}

// Helpers

fn echo_diagnostic(span: diagnostic.Span) -> Diagnostic {
  Diagnostic(
    code: "fixture/no-echo",
    severity: diagnostic.Warning,
    title: "Echo left in the code",
    url: None,
    location: Some(Location(
      path: "src/app.gleam",
      primary: Label(span, "This prints when it runs"),
      secondary: [],
      fix: None,
    )),
    message: ["`echo` prints its value each time it runs."],
    hint: Some("Remove it once you're done debugging."),
  )
}

// A `[[tools.grice.ignore]]` entry.
fn ignore(paths: List(String), rules: List(String), reason: String) -> String {
  let strings = fn(items) {
    "["
    <> string.join(list.map(items, fn(item) { "\"" <> item <> "\"" }), ", ")
    <> "]"
  }
  "[[tools.grice.ignore]]\npaths = "
  <> strings(paths)
  <> "\nrules = "
  <> strings(rules)
  <> "\nreason = \""
  <> reason
  <> "\"\n"
}

// How an invalid-report message gives the offsets of a span that isn't
// valid in `smiling`, and the source's length: in bytes where glance
// counts them, and as offsets and UTF-16 code units where it counts
// those, since such a span can't be turned into bytes.
fn unconverted(start: Int, end: Int) -> #(String, String) {
  let #(unit, units) = case line_index.tree_units() {
    line_index.Bytes -> #("byte ", " bytes")
    line_index.CodeUnits -> #("offset ", " UTF-16 code units")
  }
  #(
    "from "
      <> unit
      <> int.to_string(start)
      <> " to "
      <> unit
      <> int.to_string(end),
    int.to_string(support.tree_length(smiling)) <> units,
  )
}

fn first_paragraph(code: String) -> String {
  "The rule `"
  <> code
  <> "` reported a problem in the module `app`, at `src/app.gleam`, with a span that isn't valid for the module's source. grice can't show where it points, so the report is dropped."
}

fn check_rules(rules: List(Rule)) -> Result(runner.Linted, List(Diagnostic)) {
  runner.run(support.project("", [#("src/app.gleam", "")], []), rules)
}

fn is_rejected(code: String) -> Bool {
  result.is_error(check_rules([support.named(code)]))
}

@target(erlang)
type Pid

@target(erlang)
@external(erlang, "grice_test_ffi", "self_pid")
fn self_pid() -> Pid
