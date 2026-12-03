//// Tests for the command line, run in memory with `cli.execute`: the
//// arguments and the help, listing and explaining rules, finding the root,
//// what a run prints and the code it exits with, colour, the stats and
//// failed runs, mostly as snapshots.

import birdie
import glance
import gleam/bit_array
import gleam/dict
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/set
import gleam/string
import grice/diagnostic.{Diagnostic, Label, Location, Span}
import grice/fixture_rules
import grice/internal/cli
import grice/internal/config
import grice/internal/line_index
import grice/internal/loader.{type LoadError, type Project}
import grice/internal/stats
import grice/rule.{type Rule}
import grice/rules
import grice/support

// Arguments
//
// What the command line accepts, and how it says what it doesn't.

pub fn help_shows_the_options_and_exit_codes_test() {
  let outcome = execute(["--help"], echo_project())
  assert outcome.stderr == ""
  assert outcome.exit_code == 0
  assert execute(["-h"], echo_project()) == outcome
  // Help wins over the other options, given once each.
  assert execute(["--strict", "-h", "--format", "json"], echo_project())
    == outcome
  birdie.snap(outcome.stdout, title: "cli: help")
}

pub fn usage_errors_go_to_stderr_with_exit_code_2_test() {
  let cases = [
    ["--nope"],
    ["-x"],
    ["--strict=yes"],
    ["src/app.gleam"],
    [""],
    ["--"],
    ["--strict", "--", "--stats"],
    ["--format"],
    ["--format="],
    ["--format", "xml"],
    ["--format=JSON"],
    ["--strict", "--strict"],
    ["--format", "json", "--format=human"],
    ["-h", "--help"],
  ]
  let errors =
    list.map(cases, fn(arguments) {
      let outcome = execute(arguments, echo_project())
      assert outcome.stdout == ""
      assert outcome.exit_code == 2
      string.inspect(arguments) <> "\n" <> outcome.stderr
    })
  birdie.snap(string.join(errors, "\n"), title: "cli: usage errors")
}

// Each format may follow `=`, and `--stats` adds the measurements to it:
// in SARIF to the invocation's properties, and in GitHub's after the
// summary.
pub fn every_format_is_accepted_test() {
  let formats = [
    #(
      "sarif",
      "{\n  \"$schema\"",
      "\"toolExecutionNotifications\": [],\n          \"properties\": {\n            \"stats\": {\n",
    ),
    #("github", "::warning file=/home/me/app/src/app.gleam,", "\nStats:\n"),
  ]
  let wrong =
    list.filter(formats, fn(entry) {
      let #(format, start, stats) = entry
      let outcome = execute(["--format", format], echo_project())
      let measured = execute(["--stats", "--format=" <> format], echo_project())
      outcome.stderr != ""
      || !string.starts_with(outcome.stdout, start)
      || execute(["--format=" <> format], echo_project()) != outcome
      || !string.contains(measured.stdout, stats)
    })
  assert wrong == []
}

pub fn options_are_accepted_in_any_order_test() {
  let options = [
    "--warnings-as-errors", "--strict", "--no-color", "--stats", "--format=json",
  ]
  let outcomes =
    [
      options,
      list.reverse(options),
      [
        "--stats", "--format", "json", "--strict", "--no-color",
        "--warnings-as-errors",
      ],
    ]
    |> list.map(execute(_, echo_project()))
  let assert [first, ..rest] = outcomes
  assert first.exit_code == 1
  assert list.all(rest, fn(outcome) { outcome == first })
}

// Listing rules
//
// `--list-rules` prints the run's rules, in its order, and loads nothing:
// these runs find no root, and their loader fails the test if called.

pub fn list_rules_for_the_default_set_test() {
  let outcome = describe(["--list-rules"], rules.default())
  assert outcome.stderr == "" && outcome.exit_code == 0
  birdie.snap(outcome.stdout, title: "cli: --list-rules for the default set")
}

// The columns fit the longest code and `warning`, each severity is the one
// the run reports with, and a title's line breaks become spaces.
pub fn list_rules_shows_severities_and_titles_on_one_line_test() {
  let line_breaks =
    rule.module("fixture/line-breaks", title: "One\r\nTwo\rThree\nFour")
    |> rule.with_context(initial: Nil)
    |> rule.build
    |> rule.with_severity(diagnostic.Note)
  let set = [
    fixture_rules.no_echo() |> rule.with_severity(diagnostic.Error),
    line_breaks,
    rules.no_echo(),
  ]
  assert describe(["--list-rules"], set)
    == printed([
      "fixture/no-echo      error    Echo left in the code",
      "fixture/line-breaks  note     One Two Three Four",
      "grice_rules/no-echo  warning  Leftover `echo`",
      "",
      "3 rules. `--explain <code>` describes one.",
    ])
}

pub fn list_rules_with_one_rule_or_none_test() {
  assert describe(["--list-rules"], [fixture_rules.no_echo()])
    == printed([
      "fixture/no-echo  warning  Echo left in the code",
      "",
      "1 rule. `--explain <code>` describes one.",
    ])
  assert describe(["--list-rules"], []) == printed(["The run has no rules."])
}

// Inside a project too, neither mode loads it.
pub fn list_rules_and_explain_load_nothing_in_a_project_test() {
  let inside = cli.Environment(..environment(), terminal: True)
  let listed = describe_in(inside, ["--list-rules"], rules.default())
  assert listed.exit_code == 0
  assert listed == describe(["--list-rules"], rules.default())
  let explained = ["--explain", "grice_rules/no-echo"]
  assert describe_in(inside, explained, rules.default())
    == describe(explained, rules.default())
}

// The rule set is checked as a run checks it, and a problem fails as the
// run fails, uncoloured although standard output is a terminal.
pub fn list_rules_and_explain_check_the_rule_set_test() {
  let set = [fixture_rules.no_echo(), fixture_rules.no_echo()]
  let failed = execute_in(environment(), [], echo_project(), set)
  assert describe(["--list-rules"], set) == failed
  assert describe(["--explain", "fixture/no-echo"], set) == failed
  assert describe(["--explain", "grice_rules/no-echo"], set) == failed
}

// Explaining a rule
//
// `--explain` describes the run's rule with a code, or else the built-in
// with it, and loads nothing either.

// The code may also follow `=`.
pub fn explain_a_built_in_of_the_run_test() {
  let outcome = describe(["--explain", "grice_rules/no-echo"], rules.default())
  assert outcome.stderr == "" && outcome.exit_code == 0
  assert describe(["--explain=grice_rules/no-echo"], rules.default()) == outcome
  birdie.snap(outcome.stdout, title: "cli: --explain for a built-in of the run")
}

pub fn explain_a_built_in_outside_the_run_test() {
  assert describe(["--explain", "grice_rules/fold-plus"], rules.default())
    == printed([
      "grice_rules/fold-plus: A fold that sums",
      "",
      "A `list.fold` that sums a list of ints from 0, for `int.sum`.",
      "",
      "Set:         the simplify pack, rules.simplify()",
      "Added in:    0.3.0",
      "Severity:    warning",
      "Types:       needed",
      "Sees:        the lint set",
      "In this run: no",
      "",
      "Documentation:",
      "https://github.com/alvivi/grice/blob/main/docs/RULES.md#fold-plus",
    ])
}

// The run's severity and URL, with the built-in's summary, set and release.
pub fn explain_a_built_in_with_its_own_severity_and_url_test() {
  let set = [
    rules.no_echo()
    |> rule.with_severity(diagnostic.Error)
    |> rule.with_url("https://example.com/lint#echo"),
  ]
  assert describe(["--explain", "grice_rules/no-echo"], set)
    == printed([
      "grice_rules/no-echo: Leftover `echo`",
      "",
      "An `echo` left outside `test/` and `dev/`.",
      "",
      "Set:         the default set, rules.default()",
      "Added in:    0.2.0",
      "Severity:    error",
      "Types:       not needed",
      "Sees:        the lint set",
      "In this run: yes",
      "",
      "Documentation:",
      "https://example.com/lint#echo",
    ])
}

// A rule of the client's, without a URL, that took a built-in's code is
// described as itself, and hides the built-in.
pub fn explain_a_client_rule_with_a_built_ins_code_test() {
  assert describe(["--explain", "grice_rules/no-echo"], [
      support.named("grice_rules/no-echo"),
    ])
    == printed([
      "grice_rules/no-echo: Made in a test",
      "",
      "Severity:    warning",
      "Types:       not needed",
      "Sees:        the lint set",
      "In this run: yes",
    ])
}

// A rule of the client's with a URL, typed and seeing the whole project.
pub fn explain_a_typed_whole_project_rule_with_a_url_test() {
  let whole =
    rule.project("fixture/whole", title: "Sees\r\nthe\rwhole\nproject")
    |> rule.typed
    |> rule.whole_project
    |> rule.per_module(fn(_module_facts) { Nil })
    |> rule.final(fn(_summaries) { [] })
    |> rule.with_severity(diagnostic.Note)
    |> rule.with_url("https://example.com/lint#whole")
  assert describe(["--explain", "fixture/whole"], [
      fixture_rules.no_echo(),
      whole,
    ])
    == printed([
      "fixture/whole: Sees the whole project",
      "",
      "Severity:    note",
      "Types:       needed",
      "Sees:        the whole project",
      "In this run: yes",
      "",
      "Documentation:",
      "https://example.com/lint#whole",
    ])
}

// The code is quoted as a Gleam string, with escapes, and the question
// names the closest code of the run's rules and the built-ins, when one is
// close enough. `--explain` takes the argument after it as its code,
// whatever it looks like, `--help` included.
pub fn explain_an_unknown_code_test() {
  let unknown = fn(what) {
    refused([
      "error: " <> what,
      "Run with --list-rules to see this run's rules.",
    ])
  }
  assert describe(["--explain", "my_app/un\"heard\nof"], rules.default())
    == unknown("no rule has the code \"my_app/un\\\"heard\\nof\".")
  assert describe(["--explain", "fixture/no-ech"], [fixture_rules.no_echo()])
    == unknown(
      "no rule has the code \"fixture/no-ech\". Did you mean `fixture/no-echo`?",
    )
  assert describe(["--explain", "grice_rules/fold-pluss"], rules.default())
    == unknown(
      "no rule has the code \"grice_rules/fold-pluss\". Did you mean `grice_rules/fold-plus`?",
    )
  assert describe(["--explain", "grice/parse-error"], rules.default())
    == unknown(
      "codes starting with `grice/` are reserved for grice's own diagnostics, which aren't rules: each one's message says what it means.",
    )
  assert describe(["--explain", "--help"], rules.default())
    == unknown("no rule has the code \"--help\".")
}

// A built-in made here, marked as the built-ins are, stays unreleased
// whatever releases the catalogue's built-ins name. Its summary is wrapped
// as a message paragraph is.
pub fn explain_an_unreleased_built_in_test() {
  let entry =
    rules.Builtin(
      rule: rule.built_in(fixture_rules.no_echo()),
      set: rules.LibraryPack,
      added: rules.Unreleased,
      summary: "An `echo` that this summary describes at enough length that it doesn't fit on one line.",
    )
  assert cli.explain_built_in(entry)
    == text([
      "fixture/no-echo: Echo left in the code",
      "",
      "An `echo` that this summary describes at enough length that it doesn't fit",
      "on one line.",
      "",
      "Set:         the library pack, rules.library()",
      "Added in:    not released yet",
      "Severity:    warning",
      "Types:       not needed",
      "Sees:        the lint set",
      "In this run: no",
    ])
}

// A rule of the preview pack names its pack.
pub fn explain_a_preview_rule_names_its_pack_test() {
  let assert Ok(entry) =
    list.find(rules.builtins(), fn(entry) {
      rule.code(entry.rule) == "grice_rules/random-always-zero"
    })
  assert entry.set == rules.PreviewPack
  assert string.contains(
    cli.explain_built_in(entry),
    "\nSet:         the preview pack, rules.preview()\n",
  )
}

// Their arguments
//
// The two options parse as the others do, and stand alone but for `--help`.

// Once every argument parsed, the help wins over the two options.
pub fn help_wins_over_list_rules_and_explain_test() {
  let help = describe(["--help"], rules.default())
  assert describe(["--list-rules", "--strict", "--help"], rules.default())
    == help
  assert describe(["-h", "--explain", "grice_rules/no-echo"], rules.default())
    == help
}

pub fn list_rules_and_explain_usage_errors_test() {
  let listing = "--list-rules takes no other option but --help"
  let explaining = "--explain takes no other option but --help"
  let no_code = "--explain needs a rule code"
  let cases = [
    #(
      ["--help", "--list-rules", "--list-rules"],
      "--list-rules is given more than once",
    ),
    #(["--help", "--explain"], no_code),
    #(["--explain"], no_code),
    #(["--explain="], no_code),
    #(["--explain", ""], no_code),
    #(["--explain", "x", "--explain=y"], "--explain is given more than once"),
    #(["--explain=x", "--explain", "y"], "--explain is given more than once"),
    #(["--list-rules", "--explain", "x"], listing),
    #(["--explain", "x", "--list-rules"], explaining),
  ]
  let with_run_options =
    [
      ["--format", "json"],
      ["--format=human"],
      ["--warnings-as-errors"],
      ["--strict"],
      ["--no-color"],
      ["--stats"],
    ]
    |> list.flat_map(fn(option) {
      [
        #(["--explain", "x", ..option], explaining),
        #(list.append(option, ["--explain", "x"]), explaining),
        #(["--list-rules", ..option], listing),
        #(list.append(option, ["--list-rules"]), listing),
      ]
    })
  let wrong =
    list.filter(list.append(cases, with_run_options), fn(entry) {
      describe(entry.0, [])
      != refused(["error: " <> entry.1, "Run with --help to see the options."])
    })
  assert wrong == []
}

// The root
//
// Where a run finds its project.

pub fn the_root_is_the_nearest_directory_with_a_gleam_toml_test() {
  let files = set.from_list(["/home/me/app/gleam.toml", "/gleam.toml"])
  let is_file = set.contains(files, _)
  assert cli.find_root("/home/me/app", is_file) == Ok("/home/me/app")
  assert cli.find_root("/home/me/app/test/deep", is_file) == Ok("/home/me/app")
  assert cli.find_root("/home/me", is_file) == Ok("/")
  assert cli.find_root("/home/me", fn(_) { False }) == Error(Nil)
  // At the top, the path checked is `/gleam.toml`, not `//gleam.toml`.
  assert cli.find_root("/", fn(path) { path == "/gleam.toml" }) == Ok("/")
}

// Runs
//
// What a completed run prints, its stats included.

pub fn a_clean_run_test() {
  let clean = Ok(project_of("pub fn main() { 1 }\n"))
  assert execute([], clean)
    == cli.Outcome(
      stdout: "No diagnostics in 1 module.\n",
      stderr: "",
      exit_code: 0,
    )
}

pub fn paths_are_relative_to_the_working_directory_test() {
  let environment =
    cli.Environment(..environment(), directory: root <> "/test/unit")
  let outcome = execute_in(environment, [], echo_project(), echo_rules())
  birdie.snap(outcome.stdout, title: "cli: paths from a subdirectory")
}

// One warning and one coverage gap, and nothing else.
pub fn options_that_fail_the_run_say_so_test() {
  let project =
    project_of(
      "pub fn main() {\n  echo 1\n}\n\npub fn skipped() {\n  1 + \"one\"\n}\n",
    )
  let rules = [fixture_rules.no_echo(), fixture_rules.discarded_result()]
  let summaries =
    [
      [],
      ["--warnings-as-errors"],
      ["--strict"],
      ["--strict", "--warnings-as-errors"],
    ]
    |> list.map(fn(arguments) {
      let outcome = execute_in(environment(), arguments, Ok(project), rules)
      let assert Ok(summary) = list.last(string.split(outcome.stdout, "\n\n"))
      string.inspect(arguments)
      <> " exits with "
      <> int.to_string(outcome.exit_code)
      <> "\n"
      <> summary
    })
  birdie.snap(
    string.join(summaries, "\n"),
    title: "cli: options that fail the run",
  )
}

pub fn the_stats_come_after_the_summary_test() {
  let outcome = execute(["--stats"], echo_project())
  birdie.snap(outcome.stdout, title: "cli: stats")
}

// The counting clock's n-th reading is `Sample(n * n, Some(n * n * n))`:
// the run starts at the first, loads from the second to the third and
// lints until the fourth, so each phase differs in both counters.
pub fn stats_measure_loading_linting_and_the_whole_run_test() {
  let outcome = execute(["--stats", "--format", "json"], echo_project())
  let phase = fn(name) {
    use milliseconds <- decode.subfield([name, "milliseconds"], decode.int)
    use reductions <- decode.subfield([name, "reductions"], decode.int)
    decode.success(#(milliseconds, reductions))
  }
  assert json.parse(outcome.stdout, phases(phase))
    == Ok([#(5, 19), #(7, 37), #(15, 63)])
}

// On a runtime that counts no reductions, such as JavaScript, the stats
// have no reductions column, and the document's reductions are `null`.
pub fn stats_without_reductions_test() {
  let run = fn(arguments) {
    execute_with(
      environment(),
      arguments,
      echo_project(),
      echo_rules(),
      support.counting_clock(),
    )
  }
  let reductions =
    phases(fn(name) {
      decode.subfield(
        [name, "reductions"],
        decode.optional(decode.int),
        decode.success,
      )
    })
  assert json.parse(run(["--stats", "--format", "json"]).stdout, reductions)
    == Ok([None, None, None])
  birdie.snap(run(["--stats"]).stdout, title: "cli: stats without reductions")
}

// `app` imports `helper`, which is excluded but still loaded, and a
// dependency module, so a lint set of one module loads two, with one
// dependency module, for two rules, one of them typed.
pub fn stats_count_the_load_set_dependencies_and_rules_test() {
  let project =
    support.project(
      "[tools.grice]\nexclude = [\"src/helper.gleam\"]\n",
      [
        #(
          "src/app.gleam",
          "import dep/box\nimport helper\n\npub fn main() {\n  helper.one() + box.two()\n}\n",
        ),
        #("src/helper.gleam", "pub fn one() {\n  1\n}\n"),
      ],
      [#("dep/box", "pub fn two() {\n  2\n}\n")],
    )
  let rules = [fixture_rules.no_echo(), fixture_rules.discarded_result()]
  let run = execute_in(environment(), _, Ok(project), rules)
  let counts = {
    use loaded <- decode.subfield(["stats", "modules", "loaded"], decode.int)
    use dependencies <- decode.subfield(
      ["stats", "modules", "dependencies"],
      decode.int,
    )
    use rules <- decode.subfield(["stats", "rules"], decode.int)
    use types <- decode.subfield(["stats", "types"], decode.bool)
    decode.success(#(loaded, dependencies, rules, types))
  }
  assert json.parse(run(["--stats", "--format", "json"]).stdout, counts)
    == Ok(#(2, 1, 2, True))
  assert string.contains(
    run(["--stats"]).stdout,
    "\n  2 project modules, 1 dependency module, 2 rules, types inferred.\n",
  )
}

// A whole-project rule's finding, hidden by a suppression, then the same
// project with a test module that doesn't parse, and a typed one with a
// test module girard can't type. A skipped rule's suppression is unchecked
// rather than unused, and the incomplete project's note and the test
// module's type gap fail the run only under `--strict`.
pub fn a_whole_project_run_fails_only_on_its_gaps_under_strict_test() {
  let app =
    "// grice-ignore-file fixture/whole-project-view: The test hides it.\npub fn main() { 1 }\n"
  let typed =
    rule.project("fixture/typed-whole", title: "Made in a test")
    |> rule.typed
    |> rule.whole_project
    |> rule.per_module(fn(_facts) { Nil })
    |> rule.final(fn(_summaries) { [] })
  let view = support.whole_project_view()
  let cases = [
    #(app, "pub fn main_test() { 1 }\n", view, ["No diagnostics"], [0, 0, 0]),
    #(app, "pub fn (", view, ["grice/incomplete-project"], [0, 0, 1]),
    #(
      "pub fn main() { 1 }\n",
      "pub fn bad() { 1 + \"one\" }\n",
      typed,
      ["grice/untyped-definition"],
      [0, 0, 1],
    ),
  ]
  list.each(cases, fn(entry) {
    let #(app, test_module, whole_rule, codes, exit_codes) = entry
    let project =
      support.whole_project("", [
        #("src/app.gleam", app),
        #("test/app_test.gleam", test_module),
      ])
    let outcomes =
      list.map(
        [["--stats"], ["--warnings-as-errors"], ["--strict"]],
        fn(arguments) {
          execute_in(environment(), arguments, Ok(project), [whole_rule])
        },
      )
    assert list.map(outcomes, fn(outcome) { outcome.exit_code }) == exit_codes
    let assert [outcome, ..] = outcomes
    assert list.all(codes, string.contains(outcome.stdout, _))
    assert !string.contains(outcome.stdout, "unused-suppression")
    // The stats count every module the whole-project load read.
    assert string.contains(outcome.stdout, "\n  2 project modules,")
  })
}

// Exit codes
//
// Which runs exit with 0, 1 or 2, the same in every format.

pub fn exit_codes_follow_what_the_run_shows_test() {
  let echo_at = fn(severity) {
    #(project_of("pub fn main() { echo 1 }\n"), [
      fixture_rules.no_echo() |> rule.with_severity(severity),
    ])
  }
  let gap = #(project_of("pub fn f() { 1 + \"one\" }\n"), [
    fixture_rules.discarded_result(),
  ])
  let unused = #(
    project_of("// grice-ignore fixture/no-echo: why\npub fn main() { 1 }\n"),
    echo_rules(),
  )
  let invalid = #(
    project_of("// grice-ignore fixture/no-echo\npub fn main() { 1 }\n"),
    echo_rules(),
  )
  let clean = #(project_of("pub fn main() { 1 }\n"), [])
  let out_of_bounds = #(project_of("pub fn main() { 1 }\n"), [
    rule.module("fixture/out-of-bounds", title: "Out of bounds")
    |> rule.with_context(initial: Nil)
    |> rule.on_module_end(fn(_context, _facts) {
      [rule.report(at: glance.Span(0, 99), label: "Past the end")]
    })
    |> rule.build,
  ])
  let ignore =
    "[[tools.grice.ignore]]\npaths = [\"src/\"]\nrules = [\"fixture/nope\"]\nreason = \"why\"\n"
  let table = [
    #(clean, [], 0),
    #(clean, ["--strict", "--warnings-as-errors"], 0),
    #(#(project_of("pub fn ("), []), [], 1),
    #(echo_at(diagnostic.Error), [], 1),
    #(echo_at(diagnostic.Warning), [], 0),
    #(echo_at(diagnostic.Warning), ["--warnings-as-errors"], 1),
    #(echo_at(diagnostic.Note), ["--warnings-as-errors", "--strict"], 0),
    #(unused, [], 0),
    #(unused, ["--warnings-as-errors"], 1),
    #(invalid, ["--warnings-as-errors"], 1),
    #(gap, [], 0),
    #(gap, ["--warnings-as-errors"], 0),
    #(gap, ["--strict"], 1),
    // A rule's report with a bad span is shown as a `grice/invalid-report`
    // error, and the run completes.
    #(out_of_bounds, [], 1),
    // An invalid rule set, or an ignore of a rule that isn't in the run,
    // leaves no result.
    #(
      #(project_of(""), [fixture_rules.no_echo(), fixture_rules.no_echo()]),
      [],
      2,
    ),
    #(#(support.project(ignore, [#("src/app.gleam", "")], []), []), [], 2),
  ]
  let wrong =
    list.flat_map(["human", "json", "sarif", "github"], fn(format) {
      list.filter(table, fn(entry) {
        let #(#(project, rules), arguments, expected) = entry
        let arguments = ["--format", format, ..arguments]
        let outcome = execute_in(environment(), arguments, Ok(project), rules)
        outcome.exit_code != expected || outcome.stderr != ""
      })
    })
  assert wrong == []
  let #(project, rules) = out_of_bounds
  assert string.starts_with(
    execute_in(environment(), [], Ok(project), rules).stdout,
    "error[grice/invalid-report]",
  )
}

// After its commands, the GitHub output ends as the human output does:
// the summary, the failing sentence and the stats.
pub fn the_github_output_ends_as_the_human_output_test() {
  let options = ["--warnings-as-errors", "--stats"]
  let assert [_command, ..rest] =
    string.split(
      execute(["--format", "github", ..options], echo_project()).stdout,
      "\n",
    )
  let rest = string.join(rest, "\n")
  assert string.starts_with(rest, "1 warning in 1 module.\nThe run fails:")
  assert string.ends_with(
    execute(options, echo_project()).stdout,
    "\n\n" <> rest,
  )
}

pub fn severities_print_unchanged_under_warnings_as_errors_test() {
  let outcome = execute(["--warnings-as-errors"], echo_project())
  assert string.starts_with(outcome.stdout, "warning[fixture/no-echo]")
  assert outcome.exit_code == 1
}

// Colour
//
// When human output is coloured.

pub fn colour_needs_a_terminal_no_no_color_and_human_output_test() {
  let table = [
    #(True, False, [], True),
    #(False, False, [], False),
    #(True, True, [], False),
    #(True, False, ["--no-color"], False),
    #(True, False, ["--format", "json"], False),
    #(True, False, ["--format", "sarif"], False),
    #(True, False, ["--format", "github"], False),
  ]
  let wrong =
    list.filter(table, fn(entry) {
      let #(terminal, no_color, arguments, coloured) = entry
      let environment = cli.Environment(..environment(), terminal:, no_color:)
      let outcome =
        execute_in(environment, arguments, echo_project(), echo_rules())
      string.contains(outcome.stdout, "\u{1b}[") != coloured
    })
  assert wrong == []
}

pub fn colour_test() {
  let environment = cli.Environment(..environment(), terminal: True)
  let outcome = execute_in(environment, [], echo_project(), echo_rules())
  birdie.snap(outcome.stdout, title: "cli: colour")
}

// Failed runs
//
// Each reason a run has no result gives the document of a failed run. The
// catalogue shows each diagnostic as a person sees it, and one run here
// shows the line that closes a failed run.

pub fn a_failed_run_says_it_didnt_complete_test() {
  let environment = cli.Environment(..environment(), root: Error(Nil))
  let outcome = execute_in(environment, [], echo_project(), echo_rules())
  assert outcome.exit_code == 2
  birdie.snap(outcome.stdout, title: "cli: a failed run in human output")
}

pub fn a_run_without_a_project_test() {
  let environment = cli.Environment(..environment(), root: Error(Nil))
  snap_failure(environment, echo_project(), echo_rules(), "without a project")
}

pub fn a_run_with_an_invalid_configuration_test() {
  let assert Error(problems) =
    config.parse("[tools.grice]\nincludes = [\"src/\"]\n")
  let loaded = Error(loader.InvalidConfig(problems))
  snap_failure(
    environment(),
    loaded,
    echo_rules(),
    "with an invalid configuration",
  )
}

pub fn a_run_with_an_unreadable_file_test() {
  let loaded = Error(loader.CannotRead("src/app.gleam", "Permission denied"))
  snap_failure(environment(), loaded, echo_rules(), "with an unreadable file")
}

pub fn a_run_with_an_invalid_manifest_test() {
  let loaded =
    Error(loader.InvalidManifest("`packages` in `manifest.toml` isn't a list"))
  snap_failure(environment(), loaded, echo_rules(), "with an invalid manifest")
}

pub fn a_run_with_an_invalid_rule_set_test() {
  let rules = [fixture_rules.no_echo(), fixture_rules.no_echo()]
  snap_failure(environment(), echo_project(), rules, "with an invalid rule set")
}

// The runner checks what rules report, but takes the loader's parse errors
// as they are, so a broken one stands in for a bug in grice.
pub fn a_run_that_cant_render_test() {
  let broken =
    Diagnostic(
      code: "grice/parse-error",
      severity: diagnostic.Error,
      title: "Broken",
      url: None,
      location: Some(Location(
        path: "src/app.gleam",
        primary: Label(Span(0, 9), "here"),
        secondary: [],
        fix: None,
      )),
      message: [],
      hint: None,
    )
  let project = loader.Project(..project_of("x\n"), diagnostics: [broken])
  snap_failure(environment(), Ok(project), echo_rules(), "with a render error")
}

// Byte order marks
//
// A file is read as its bytes, with every leading U+FEFF, on both targets,
// so a module starting with one doesn't parse, as glance stops at it. The
// files are written to disk byte by byte and loaded from there, since a
// project in memory starts after decoding.

pub fn leading_byte_order_marks_are_kept_test() {
  let directory = support.fixture_directory("byte_order_marks")
  let root = support.absolute(directory)
  let mark = <<0xEF, 0xBB, 0xBF>>
  let module = <<"pub fn main() {\n  1\n}\n":utf8>>
  let cases = [
    #("One mark", <<mark:bits, module:bits>>, 1),
    #("Two marks", <<mark:bits, mark:bits, module:bits>>, 1),
    #("Only a mark", mark, 1),
    #("A mark and bytes that aren't UTF-8", <<mark:bits, 0xFF>>, 2),
  ]
  let outputs =
    list.map(cases, fn(entry) {
      let #(name, bytes, exit_code) = entry
      support.write_fixture(directory, [
        #("gleam.toml", "name = \"app\"\n"),
        #("manifest.toml", "packages = []\n"),
      ])
      support.write_bytes(directory <> "/src/app.gleam", bytes)
      let outcome =
        cli.execute(
          [],
          support.environment(root),
          loader.load_project,
          [],
          support.counting_sample(),
        )
      assert outcome.exit_code == exit_code
      assert outcome.stderr == ""
      // The source is every byte of the file.
      case loader.load_project(root, loader.LoadLintSet) {
        Ok(project) -> {
          let assert Ok(loaded) = dict.get(project.modules, "app")
          assert bit_array.from_string(line_index.source(loaded.source))
            == bytes
        }
        Error(_cannot_read) -> Nil
      }
      name
      <> ", exit code "
      <> int.to_string(outcome.exit_code)
      <> ":\n\n"
      <> outcome.stdout
    })
  support.cleanup(directory)
  birdie.snap(
    string.join(outputs, "\n"),
    title: "cli: leading byte order marks",
  )
}

// Helpers
//
// Running in memory with a counting clock, and small projects to run on.

const root = "/home/me/app"

fn environment() -> cli.Environment {
  support.environment(root)
}

fn echo_rules() -> List(Rule) {
  [fixture_rules.no_echo()]
}

// Run with `rules` where no root was found and standard output is a
// terminal, with a loader that fails the test if it's called, as
// `--list-rules` and `--explain` load nothing and never colour.
fn describe(arguments: List(String), rules: List(Rule)) -> cli.Outcome {
  cli.Environment(..environment(), root: Error(Nil), terminal: True)
  |> describe_in(arguments, rules)
}

// Run as `describe` does, in `environment`.
fn describe_in(
  environment: cli.Environment,
  arguments: List(String),
  rules: List(Rule),
) -> cli.Outcome {
  cli.execute(
    arguments,
    environment,
    fn(_root, _scope) { panic as "--list-rules and --explain load nothing" },
    rules,
    support.counting_sample(),
  )
}

// What `describe` gives for output on standard output, each line ending
// with a newline, and exit code 0.
fn printed(lines: List(String)) -> cli.Outcome {
  cli.Outcome(stdout: text(lines), stderr: "", exit_code: 0)
}

// What `describe` gives for an error, on standard error, each line ending
// with a newline, and exit code 2.
fn refused(lines: List(String)) -> cli.Outcome {
  cli.Outcome(stdout: "", stderr: text(lines), exit_code: 2)
}

fn text(lines: List(String)) -> String {
  string.concat(list.map(lines, fn(line) { line <> "\n" }))
}

// Run in the root with `fixture/no-echo`.
fn execute(
  arguments: List(String),
  loaded: Result(Project, LoadError),
) -> cli.Outcome {
  execute_in(environment(), arguments, loaded, echo_rules())
}

// Run with `rules` and a counting clock, loading `loaded`, at the root it's
// asked for.
fn execute_in(
  environment: cli.Environment,
  arguments: List(String),
  loaded: Result(Project, LoadError),
  rules: List(Rule),
) -> cli.Outcome {
  execute_with(environment, arguments, loaded, rules, support.counting_sample())
}

// Run as `execute_in` does, with `clock` as the clock.
fn execute_with(
  environment: cli.Environment,
  arguments: List(String),
  loaded: Result(Project, LoadError),
  rules: List(Rule),
  clock: fn() -> stats.Sample,
) -> cli.Outcome {
  // The command line loads as much of the project as the rules need, which
  // is how much of it `loaded` holds.
  let load = fn(root, scope) {
    use project <- result.map(loaded)
    let loaded = case project.scope {
      loader.LintSet -> loader.LoadLintSet
      loader.WholeProject(..) -> loader.LoadWholeProject
    }
    assert scope == loaded
    loader.Project(..project, root:)
  }
  cli.execute(arguments, environment, load, rules, clock)
}

// The load, lint and total phases of a document's stats, each read with
// `phase`.
fn phases(phase: fn(String) -> decode.Decoder(a)) -> decode.Decoder(List(a)) {
  use load <- decode.field("stats", phase("load"))
  use lint <- decode.field("stats", phase("lint"))
  use total <- decode.field("stats", phase("total"))
  decode.success([load, lint, total])
}

// A project whose only module, `src/app.gleam`, holds `source`.
fn project_of(source: String) -> Project {
  support.project("", [#("src/app.gleam", source)], [])
}

fn echo_project() -> Result(Project, LoadError) {
  Ok(project_of("pub fn main() {\n  echo 1\n}\n"))
}

// A failed run's document. Its human output exits the same way and ends
// with the closing line.
fn snap_failure(
  environment: cli.Environment,
  loaded: Result(Project, LoadError),
  rules: List(Rule),
  name: String,
) -> Nil {
  let human = execute_in(environment, [], loaded, rules)
  let document = execute_in(environment, ["--format", "json"], loaded, rules)
  assert human.exit_code == 2 && document.exit_code == 2
  assert human.stderr == "" && document.stderr == ""
  assert string.ends_with(
    human.stdout,
    "grice couldn't complete the run. Fix the problems above and run it again.\n",
  )
  birdie.snap(document.stdout, title: "cli: a failed run " <> name)
}
