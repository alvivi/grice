//// The command line: a whole run as a pure function of its inputs.
////
//// `execute` parses the arguments, loads the project at the root, as much
//// of it as the rules need, lints it, renders the result and picks the
//// exit code, with every effect
//// passed in: the environment as a value, the loader and the clock as
//// functions. `grice.run` gathers them, prints the outcome and exits, and
//// tests pass a project in memory and a clock that counts. `--list-rules`
//// and `--explain` load nothing, whether or not a root was found: they
//// describe the rules `execute` is given and grice's built-in rules.
////
//// The report goes to standard output, in any format, a failed run's
//// included, and so do the rule list and a rule's description. Only a usage
//// error goes to standard error, since the format may be what's wrong, and
//// a code `--explain` doesn't know, as a usage error does.

import gleam/bool
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set.{type Set}
import gleam/string
import grice/coverage
import grice/diagnostic.{type Diagnostic}
import grice/internal/loader.{type Load, type LoadError, type Project}
import grice/internal/path
import grice/internal/render/github
import grice/internal/render/human.{type RenderError}
import grice/internal/render/json
import grice/internal/render/sarif
import grice/internal/runner.{type Linted}
import grice/internal/stats.{type Sample, type Stats}
import grice/internal/suggest
import grice/rule.{type Rule}
import grice/rules.{type Added, type Builtin, type BuiltinSet} as grice_rules

// The run
//
// From the arguments to the outcome: a usage error or the help stop early,
// `--list-rules` and `--explain` describe the rules, and otherwise the
// project is found, loaded, linted and rendered, or the run has no result
// and says why.

/// What a run reads from where it runs.
pub type Environment {
  Environment(
    /// The working directory, as an absolute path.
    directory: String,
    /// The project root: the first directory from `directory` upwards that
    /// holds a `gleam.toml` file, or `Error(Nil)` when there's none.
    root: Result(String, Nil),
    /// Whether `NO_COLOR` is set to something other than an empty string.
    no_color: Bool,
    /// Whether standard output is a terminal.
    terminal: Bool,
  )
}

/// What a run prints, and the status it exits with.
pub type Outcome {
  Outcome(stdout: String, stderr: String, exit_code: Int)
}

/// Run grice with `arguments` and `rules`. `load` reads the project at a
/// root, with the whole project when a rule sees it all and the load set
/// otherwise, and `sample` reads the clock and the reduction count: at the
/// start, before and after loading, and after linting, for `--stats`.
pub fn execute(
  arguments: List(String),
  environment: Environment,
  load: fn(String, Load) -> Result(Project, LoadError),
  rules: List(Rule),
  sample: fn() -> Sample,
) -> Outcome {
  let start = sample()
  case parse(arguments) {
    Error(problem) ->
      Outcome(stdout: "", stderr: usage_error(problem), exit_code: 2)
    Ok(Help) -> Outcome(stdout: help, stderr: "", exit_code: 0)
    Ok(Run(options)) ->
      run(options, environment, load:, rules:, sample:, start:)
    Ok(ListRules) -> {
      use <- checked(rules)
      Outcome(stdout: list_rules(rules), stderr: "", exit_code: 0)
    }
    Ok(Explain(code:)) -> {
      use <- checked(rules)
      explain(code, rules)
    }
  }
}

/// The first directory from `directory` upwards, `directory` included, that
/// holds a file named `gleam.toml`, by `is_file`. That's the project
/// `gleam` itself works on there.
pub fn find_root(
  directory: String,
  is_file: fn(String) -> Bool,
) -> Result(String, Nil) {
  use <- bool.guard(
    when: is_file(path.join(directory, "gleam.toml")),
    return: Ok(directory),
  )
  use parent <- result.try(path.parent(directory))
  find_root(parent, is_file)
}

type Format {
  Human(options: human.Options)
  Json
  Sarif
  Github
}

// A run that stopped before it had a result: the root, when one was
// found, and grice's own diagnostics saying why.
type Failure {
  Failure(root: Option(String), diagnostics: List(Diagnostic))
}

// Human output is coloured only on a terminal, when neither `NO_COLOR` nor
// `--no-color` says otherwise, and shows paths relative to the working
// directory, which is inside the root.
fn run(
  options: Options,
  environment: Environment,
  load load: fn(String, Load) -> Result(Project, LoadError),
  rules rules: List(Rule),
  sample sample: fn() -> Sample,
  start start: Sample,
) -> Outcome {
  let format = case options.format {
    HumanOutput ->
      Human(human.Options(
        colour: environment.terminal
          && !environment.no_color
          && !options.no_color,
        directory: environment.root
          |> result.map(path.relative(environment.directory, from: _))
          |> result.unwrap(""),
      ))
    JsonOutput -> Json
    SarifOutput -> Sarif
    GithubOutput -> Github
  }
  case complete(options, environment, format, load:, rules:, sample:, start:) {
    Ok(outcome) -> outcome
    Error(failure) -> failed(failure, format)
  }
}

// The outcome of a run that has a result, or why it has none. A render
// error is a bug in grice, and leaves the run without a result too.
fn complete(
  options: Options,
  environment: Environment,
  format: Format,
  load load: fn(String, Load) -> Result(Project, LoadError),
  rules rules: List(Rule),
  sample sample: fn() -> Sample,
  start start: Sample,
) -> Result(Outcome, Failure) {
  use root <- result.try(
    environment.root
    |> result.replace_error(Failure(None, [no_project(environment.directory)])),
  )
  let before_load = sample()
  use project <- result.try(
    load(root, runner.scope(rules))
    |> result.map_error(fn(error) { Failure(Some(root), load_error(error)) }),
  )
  let after_load = sample()
  use linted <- result.try(
    runner.run(project, rules) |> result.map_error(Failure(Some(root), _)),
  )
  let after_lint = sample()
  let stats = case options.stats {
    True ->
      Some(stats.Stats(
        loaded: dict.size(project.modules),
        dependencies: dict.size(project.dependencies),
        rules: list.length(rules),
        types: linted.coverage.types != coverage.NotRequested,
        load: stats.phase(before_load, after_load),
        lint: stats.phase(after_load, after_lint),
        total: stats.phase(start, after_lint),
      ))
    False -> None
  }
  use text <- result.map(
    render(project, linted, rules, format, options, stats)
    |> result.map_error(fn(error) {
      Failure(Some(root), [internal_error(error)])
    }),
  )
  Outcome(stdout: text, stderr: "", exit_code: exit_code(linted, options))
}

fn render(
  project: Project,
  linted: Linted,
  rules: List(Rule),
  format: Format,
  options: Options,
  stats: Option(Stats),
) -> Result(String, RenderError) {
  case format {
    Human(options: human_options) ->
      human.run(project, linted, human_options)
      |> result.map(closing(_, linted, options, stats))
    Json -> json.run(project, linted, stats)
    Sarif -> sarif.run(project, linted, rules, stats)
    Github ->
      github.run(project, linted)
      |> result.map(closing(_, linted, options, stats))
  }
}

// What the human and the GitHub output add after the summary: the
// failing sentence and the stats, when they apply.
fn closing(
  text: String,
  linted: Linted,
  options: Options,
  stats: Option(Stats),
) -> String {
  text
  <> failing_sentence(linted, options)
  <> option.map(stats, human.stats) |> option.unwrap("")
}

fn failed(failure: Failure, format: Format) -> Outcome {
  let stdout = case format {
    Human(options:) ->
      human.failure(failure.diagnostics, colour: options.colour)
    Json -> json.failure(failure.root, failure.diagnostics)
    Sarif -> sarif.failure(failure.diagnostics)
    Github -> github.failure(failure.diagnostics)
  }
  Outcome(stdout:, stderr: "", exit_code: 2)
}

// Arguments
//
// Eight options need no library. Each may be given once, in any order, and
// anything else is a usage error, so every accepted command means what it
// says. `--list-rules` and `--explain` don't lint, so they take no other
// option but `--help`, which wins over them, as over every option, once
// the arguments parse. Positional arguments are rejected for now:
// `include` and `exclude` choose what's linted.

const help =
  "grice, a type-aware linter for Gleam

Usage:
  gleam run -m grice -- [OPTIONS]
  gleam run -m <entry module> -- [OPTIONS]

grice lints the project of the nearest gleam.toml, from the working
directory upwards. `gleam run -m grice` runs grice's built-in rules; an
entry module of your own, such as dev/lint.gleam, runs yours by calling
grice.run. The `--` ends gleam's own options, so the options after it reach
grice.

Options:
  --format <FORMAT>     human (the default), json, sarif or github
  --warnings-as-errors  Fail the run when it shows a warning
  --strict              Fail the run when coverage has a gap
  --no-color            Don't colour the output
  --stats               Show how long loading and linting took
  --list-rules          List the rules this run checks
  --explain <CODE>      Describe a rule
  -h, --help            Show this help

--list-rules and --explain take no other option but --help.

Exit codes:
  0  No error shown
  1  An error shown, or a warning or a coverage gap an option counts as one
  2  No result: a usage error, a code --explain doesn't know, or the
     project or the rules couldn't be used
"

const defaults =
  Options(
    format: HumanOutput,
    warnings_as_errors: False,
    strict: False,
    no_color: False,
    stats: False,
  )

type Request {
  Help
  Run(Options)
  ListRules
  Explain(code: String)
}

// What the options given so far ask for, besides the help: a run, or the
// first of `--list-rules` and `--explain`.
type Mode {
  Lint
  Listing
  Explaining(code: String)
}

type Options {
  Options(
    format: OutputFormat,
    warnings_as_errors: Bool,
    strict: Bool,
    no_color: Bool,
    stats: Bool,
  )
}

type OutputFormat {
  HumanOutput
  JsonOutput
  SarifOutput
  GithubOutput
}

type UsageError {
  UnknownOption(option: String)
  Positional(argument: String)
  SecondSeparator
  MissingFormat
  UnknownFormat(format: String)
  Repeated(option: String)
  MissingCode
  NotAlone(mode: String)
}

fn parse(arguments: List(String)) -> Result(Request, UsageError) {
  parse_loop(arguments, defaults, Lint, set.new())
}

// `seen` holds the options given so far, `--help` for either of its forms.
fn parse_loop(
  arguments: List(String),
  options: Options,
  mode: Mode,
  seen: Set(String),
) -> Result(Request, UsageError) {
  case arguments {
    [] -> request(options, mode, seen)
    [argument, ..rest] -> {
      use #(name, options, mode, rest) <- result.try(parse_option(
        argument,
        rest,
        options,
        mode,
      ))
      use <- bool.guard(
        when: set.contains(seen, name),
        return: Error(Repeated(name)),
      )
      parse_loop(rest, options, mode, set.insert(seen, name))
    }
  }
}

// What arguments that parsed ask for: the help when it was given, and
// otherwise `mode`, alone when it's `--list-rules` or `--explain`.
fn request(
  options: Options,
  mode: Mode,
  seen: Set(String),
) -> Result(Request, UsageError) {
  let alone = set.size(seen) == 1
  case set.contains(seen, "--help"), mode {
    True, _ -> Ok(Help)
    False, Lint -> Ok(Run(options))
    False, Listing if alone -> Ok(ListRules)
    False, Explaining(code:) if alone -> Ok(Explain(code:))
    False, Listing -> Error(NotAlone("--list-rules"))
    False, Explaining(..) -> Error(NotAlone("--explain"))
  }
}

// The option `argument` names, as its canonical name, the options and the
// mode it sets, and the arguments after it and its value. Of `--list-rules`
// and `--explain`, the first sets the mode.
fn parse_option(
  argument: String,
  rest: List(String),
  options: Options,
  mode: Mode,
) -> Result(#(String, Options, Mode, List(String)), UsageError) {
  case argument, rest {
    "--format", [value, ..rest] | "--format=" <> value, rest -> {
      use format <- result.map(parse_format(value))
      #("--format", Options(..options, format:), mode, rest)
    }
    "--format", [] -> Error(MissingFormat)
    "--explain", [code, ..rest] | "--explain=" <> code, rest if code != "" ->
      Ok(#("--explain", options, first_mode(mode, Explaining(code:)), rest))
    "--explain", _ | "--explain=" <> _, _ -> Error(MissingCode)
    "--list-rules", _ ->
      Ok(#(argument, options, first_mode(mode, Listing), rest))
    "--warnings-as-errors", _ ->
      Ok(#(argument, Options(..options, warnings_as_errors: True), mode, rest))
    "--strict", _ ->
      Ok(#(argument, Options(..options, strict: True), mode, rest))
    "--no-color", _ ->
      Ok(#(argument, Options(..options, no_color: True), mode, rest))
    "--stats", _ -> Ok(#(argument, Options(..options, stats: True), mode, rest))
    "-h", _ | "--help", _ -> Ok(#("--help", options, mode, rest))
    "--", _ -> Error(SecondSeparator)
    "-" <> name, _ if name != "" -> Error(UnknownOption(argument))
    _, _ -> Error(Positional(argument))
  }
}

// `mode`, unless it's still a run, then `given`.
fn first_mode(mode: Mode, given: Mode) -> Mode {
  case mode {
    Lint -> given
    Listing | Explaining(..) -> mode
  }
}

fn parse_format(value: String) -> Result(OutputFormat, UsageError) {
  case value {
    "human" -> Ok(HumanOutput)
    "json" -> Ok(JsonOutput)
    "sarif" -> Ok(SarifOutput)
    "github" -> Ok(GithubOutput)
    "" -> Error(MissingFormat)
    _ -> Error(UnknownFormat(value))
  }
}

fn usage_error(problem: UsageError) -> String {
  let what = case problem {
    UnknownOption(option:) -> "unknown option " <> option
    Positional(argument:) ->
      "unexpected argument "
      <> string.inspect(argument)
      <> ": grice takes no paths"
    SecondSeparator -> "unexpected --, after the one that ends gleam's options"
    MissingFormat -> "--format needs a value: human, json, sarif or github"
    UnknownFormat(format:) ->
      "unknown format "
      <> string.inspect(format)
      <> ": use human, json, sarif or github"
    Repeated(option:) -> option <> " is given more than once"
    MissingCode -> "--explain needs a rule code"
    NotAlone(mode:) -> mode <> " takes no other option but --help"
  }
  "error: " <> what <> "\nRun with --help to see the options.\n"
}

// Rules
//
// `--list-rules` and `--explain` say what grice knows of the run's rules,
// and `--explain` of the built-in rules too, without loading a project.
// The rule set is checked first, as a run checks it.

/// What `--explain` prints for the built-in `entry` when no rule of the run
/// has its code.
pub fn explain_built_in(entry: Builtin) -> String {
  explanation(entry.rule, Ok(entry), in_run: False)
}

// The width of a severity's column: `warning`, the longest name, and two
// spaces.
const severity_width = 9

// The width of the names of `--explain`'s fields: `In this run:`, the
// longest, and a space.
const field_width = 13

// The outcome of `describe`, once the rule set is checked as a run checks
// it. A problem fails it as a run with no result fails, with the
// diagnostics on standard output, uncoloured, and exit code 2.
fn checked(rules: List(Rule), describe: fn() -> Outcome) -> Outcome {
  case runner.check_rules(rules) {
    [] -> describe()
    problems ->
      failed(
        Failure(None, problems),
        Human(human.Options(colour: False, directory: "")),
      )
  }
}

// One line per rule, in the run's order, with its code, the severity it
// reports with and its title in columns, then how many there are.
fn list_rules(rules: List(Rule)) -> String {
  let width =
    list.fold(rules, 0, fn(widest, lint_rule) {
      int.max(widest, string.length(rule.code(lint_rule)))
    })
    + 2
  let lines =
    list.map(rules, fn(lint_rule) {
      string.pad_end(rule.code(lint_rule), to: width, with: " ")
      <> string.pad_end(
        human.severity_name(rule.severity(lint_rule)),
        to: severity_width,
        with: " ",
      )
      <> human.one_line(rule.title(lint_rule))
      <> "\n"
    })
  let count = case rules {
    [] -> "The run has no rules.\n"
    [_, ..] ->
      "\n"
      <> human.plural(list.length(rules), "rule", "rules")
      <> ". `--explain <code>` describes one.\n"
  }
  string.concat(lines) <> count
}

// What `--explain` says of the rule of the run with `code`, or else of the
// built-in with it, or that neither exists.
fn explain(code: String, rules: List(Rule)) -> Outcome {
  let built_ins = grice_rules.builtins()
  let built_in =
    list.find(built_ins, fn(entry) { rule.code(entry.rule) == code })
  let run_rule =
    list.find(rules, fn(lint_rule) { rule.code(lint_rule) == code })
  case run_rule, built_in {
    Ok(lint_rule), _ ->
      Outcome(
        stdout: explanation(lint_rule, built_in, in_run: True),
        stderr: "",
        exit_code: 0,
      )
    Error(Nil), Ok(entry) ->
      Outcome(stdout: explain_built_in(entry), stderr: "", exit_code: 0)
    Error(Nil), Error(Nil) -> {
      let known =
        list.append(
          list.map(rules, rule.code),
          list.map(built_ins, fn(entry) { rule.code(entry.rule) }),
        )
      Outcome(stdout: "", stderr: unknown_code(code, known), exit_code: 2)
    }
  }
}

// The rule's code and title; for a rule marked as a built-in, the summary,
// set and release of `built_in`, its catalogue entry; its severity, whether
// it needs types, what it sees and whether the run has it; and its
// documentation's URL when it has one.
fn explanation(
  lint_rule: Rule,
  built_in: Result(Builtin, Nil),
  in_run in_run: Bool,
) -> String {
  let #(summary, catalogue_fields) = case rule.origin(lint_rule), built_in {
    rule.BuiltIn, Ok(entry) -> #([human.wrap(entry.summary)], [
      #("Set", set_name(entry.set)),
      #("Added in", added_name(entry.added)),
    ])
    rule.BuiltIn, Error(Nil) | rule.Custom, _ -> #([], [])
  }
  let fields =
    list.append(catalogue_fields, [
      #("Severity", human.severity_name(rule.severity(lint_rule))),
      #("Types", case rule.is_typed(lint_rule) {
        True -> "needed"
        False -> "not needed"
      }),
      #("Sees", case rule.is_whole_project(lint_rule) {
        True -> "the whole project"
        False -> "the lint set"
      }),
      #("In this run", case in_run {
        True -> "yes"
        False -> "no"
      }),
    ])
  let documentation = case rule.url(lint_rule) {
    Some(url) -> ["Documentation:\n" <> url]
    None -> []
  }
  [
    [rule.code(lint_rule) <> ": " <> human.one_line(rule.title(lint_rule))],
    summary,
    [field_lines(fields)],
    documentation,
  ]
  |> list.flatten
  |> string.join("\n\n")
  |> string.append("\n")
}

// Each field on a line of its own, its name and a colon, then its value
// in a column.
fn field_lines(fields: List(#(String, String))) -> String {
  fields
  |> list.map(fn(field) {
    string.pad_end(field.0 <> ":", to: field_width, with: " ") <> field.1
  })
  |> string.join("\n")
}

fn set_name(set: BuiltinSet) -> String {
  case set {
    grice_rules.DefaultSet -> "the default set, rules.default()"
    grice_rules.SimplifyPack -> "the simplify pack, rules.simplify()"
    grice_rules.LibraryPack -> "the library pack, rules.library()"
    grice_rules.PreviewPack -> "the preview pack, rules.preview()"
  }
}

fn added_name(added: Added) -> String {
  case added {
    grice_rules.AddedIn(version:) -> version
    grice_rules.Unreleased -> "not released yet"
  }
}

// Why `--explain` has nothing to say of `code`: it's one of grice's own
// codes, or no rule has it, with the `known` code closest to it when one
// is close enough.
fn unknown_code(code: String, known: List(String)) -> String {
  let what = case
    string.starts_with(code, rule.reserved_prefix),
    suggest.question(for: code, among: known)
  {
    True, _ ->
      "codes starting with `grice/` are reserved for grice's own diagnostics, which aren't rules: each one's message says what it means."
    False, Ok(question) ->
      "no rule has the code " <> string.inspect(code) <> ". " <> question
    False, Error(Nil) -> "no rule has the code " <> string.inspect(code) <> "."
  }
  "error: " <> what <> "\nRun with --list-rules to see this run's rules.\n"
}

// Failures
//
// Every reason a run has no result is a diagnostic with no location, so a
// failed run reads like any other, and its JSON document has them too.

/// The diagnostic for a run in `directory` with no `gleam.toml` there or
/// above it.
pub fn no_project(directory: String) -> Diagnostic {
  runner.error(
    "grice/cannot-read",
    "Can't find the project",
    [
      "grice lints the project of the nearest `gleam.toml`, but there's none in `"
      <> directory
      <> "` or any directory above it.",
    ],
    "Run grice from inside a Gleam project, such as in the directory of its `gleam.toml`.",
  )
}

/// The diagnostics for a project that couldn't be loaded.
pub fn load_error(error: LoadError) -> List(Diagnostic) {
  case error {
    loader.InvalidConfig(diagnostics:) -> diagnostics
    loader.CannotRead(path:, reason:) -> [
      runner.error(
        "grice/cannot-read",
        "Can't read a file",
        [
          "grice couldn't read `"
          <> path
          <> "`, which it needs to lint the project: "
          <> reason
          <> ".",
        ],
        "Check that it's there and that you can read it. Sources must be UTF-8.",
      ),
    ]
    loader.InvalidManifest(reason:) -> [
      runner.error(
        "grice/invalid-manifest",
        "Invalid `manifest.toml`",
        [
          "grice reads `manifest.toml` to find the sources of the project's dependencies, but "
          <> reason
          <> ".",
        ],
        "`gleam deps download` writes it again. If you edited it by hand, undo or fix the edit.",
      ),
    ]
  }
}

/// The diagnostic for a run whose result couldn't be rendered: a bug in
/// grice.
pub fn internal_error(error: RenderError) -> Diagnostic {
  runner.error(
    "grice/internal-error",
    "grice couldn't show its results",
    [
      "The run finished, but grice couldn't render its diagnostics: "
      <> human.describe_error(error)
      <> ". This is a bug in grice, not a problem in your code.",
    ],
    "Please report it at https://github.com/alvivi/grice/issues, with the rules you ran.",
  )
}

// Exit codes
//
// A completed run exits with 1 when it shows an error, or when an option
// counts its warnings or coverage gaps as errors, and with 0 otherwise.
// Notes never fail a run, and severities print as they are either way.

fn exit_code(linted: Linted, options: Options) -> Int {
  let errors =
    list.any(linted.diagnostics, fn(found) {
      found.severity == diagnostic.Error
    })
  let #(warnings, gaps) = counted_as_errors(linted, options)
  case errors || warnings + gaps > 0 {
    True -> 1
    False -> 0
  }
}

// The warnings and the coverage gaps the options count as errors.
fn counted_as_errors(linted: Linted, options: Options) -> #(Int, Int) {
  let warnings = case options.warnings_as_errors {
    True ->
      list.count(linted.diagnostics, fn(found) {
        found.severity == diagnostic.Warning
      })
    False -> 0
  }
  let gaps = case options.strict {
    True -> list.length(linted.coverage.gaps)
    False -> 0
  }
  #(warnings, gaps)
}

// The summary's last sentence, when the options fail the run, whether or
// not an error also fails it.
fn failing_sentence(linted: Linted, options: Options) -> String {
  let #(warnings, gaps) = counted_as_errors(linted, options)
  let reasons =
    [
      #("--warnings-as-errors", warnings, "warning", "warnings"),
      #("--strict", gaps, "coverage gap", "coverage gaps"),
    ]
    |> list.filter_map(fn(entry) {
      case entry {
        #(_, 0, _, _) -> Error(Nil)
        #(option, 1, one, _) ->
          Ok(option <> " counts the " <> one <> " as an error")
        #(option, count, _, many) ->
          Ok(
            option
            <> " counts the "
            <> int.to_string(count)
            <> " "
            <> many
            <> " as errors",
          )
      }
    })
  case reasons {
    [] -> ""
    [_, ..] ->
      human.wrap("The run fails: " <> string.join(reasons, " and ") <> ".")
      <> "\n"
  }
}
