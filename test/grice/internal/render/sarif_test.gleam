//// Tests for the SARIF log. Three logs are snapshots, and they pin the
//// descriptors' order with grice's own code last, described by its first
//// result, each result's `ruleIndex`, a gap's notification, and `results`
//// empty for a clean run and absent, with no rules, for a run without a
//// result. The rest checks what they show only in passing, on the log's
//// text with its indentation taken out.

import birdie
import glance
import gleam/int
import gleam/list
import gleam/option.{None}
import gleam/string
import grice/diagnostic.{Span}
import grice/fixture_rules
import grice/internal/cli
import grice/internal/config
import grice/internal/loader
import grice/internal/render/sarif
import grice/internal/runner
import grice/rule.{type Rule}
import grice/rules
import grice/support

// Logs
//
// A completed run, a clean one and one that has no result, whole.

// A built-in's finding with its URL, a client rule's with secondary
// labels, a rule at `Note`, an unused suppression, a definition girard
// can't type and an unused ignore.
pub fn a_completed_run_test() {
  let span = support.glance_span(app, _)
  let pair =
    support.on_module_end("fixture/pair", fn(_facts) {
      [
        rule.report(at: span("#(left, right)"), label: "This builds a pair")
        |> rule.with_label(at: span("left"), label: "Its first item")
        |> rule.with_label(at: span("right"), label: "")
        |> rule.with_message(["A made-up rule with secondary labels."]),
      ]
    })
  let rules = [
    rules.no_echo(),
    pair,
    fixture_rules.no_echo() |> rule.with_severity(diagnostic.Note),
    fixture_rules.discarded_result(),
  ]
  birdie.snap(
    log_of(ignore("fixture/no-echo", "Printing is the point."), app, rules),
    title: "sarif: a completed run",
  )
}

pub fn a_clean_run_test() {
  birdie.snap(log_of("", clean, [rules.no_echo()]), title: "sarif: a clean run")
}

// An invalid `gleam.toml` leaves the run without a result.
pub fn a_run_without_a_result_test() {
  let assert Error(problems) =
    config.parse("[tools.grice]\nincludes = [\"src/\"]\n")
  let outcome =
    cli.execute(
      ["--format", "sarif"],
      support.environment(root),
      fn(_root, _scope) { Error(loader.InvalidConfig(problems)) },
      [rules.no_echo()],
      support.counting_sample(),
    )
  birdie.snap(outcome.stdout, title: "sarif: a run without a result")
}

// Execution
//
// A notification that isn't an error, such as an unused ignore, leaves the
// run successful, and so does a located error, a finding that fails the
// run but leaves it complete; a gap and an invalid report don't.

pub fn execution_is_successful_only_for_a_complete_run_test() {
  let out_of_bounds =
    support.on_module_end("fixture/out-of-bounds", fn(_facts) {
      [rule.report(at: glance.Span(0, 99), label: "Past the end")]
    })
  let successful = string.contains(_, "\"executionSuccessful\": true")
  let unused = ignore("fixture/no-echo", "Old code.")
  assert successful(log_of(unused, clean, [fixture_rules.no_echo()]))
  assert !successful(log_of("", untyped, [fixture_rules.discarded_result()]))
  assert !successful(log_of("", clean, [out_of_bounds]))
  let error = fixture_rules.no_echo() |> rule.with_severity(diagnostic.Error)
  let outcome = execute(["--format", "sarif"], [error])
  assert outcome.exit_code == 1 && successful(outcome.stdout)
}

// `--stats` puts the JSON document's stats in the invocation's properties.
pub fn the_stats_are_the_json_documents_test() {
  let rules = [fixture_rules.no_echo()]
  let document = flat(execute(["--stats", "--format", "json"], rules).stdout)
  let assert Ok(#(_, stats)) = string.split_once(document, "\"stats\": ")
  assert string.contains(
    flat(execute(["--stats", "--format", "sarif"], rules).stdout),
    "\"properties\": {\"stats\": " <> string.drop_end(stats, 1) <> "}",
  )
}

// Rules
//
// A rule's texts, and `helpUri` only for a URL in its subset.

pub fn descriptors_have_their_rules_texts_test() {
  let descriptor = fn(lint_rule, short, full, help) {
    flat(log_of("", clean, [lint_rule]))
    |> string.contains(
      "\"shortDescription\": {\"text\": \""
      <> short
      <> "\"},\"fullDescription\": {\"text\": \""
      <> full
      <> "\"},\"help\": {\"text\": \""
      <> help
      <> "\"}",
    )
  }
  let one_line = "One Two Three Four"
  assert descriptor(
    titled("One\r\nTwo\rThree\nFour"),
    one_line,
    one_line,
    one_line,
  )
  // 600 codepoints, half of them two UTF-16 units each: the descriptions
  // keep 509 and `...`, and `help` all of them.
  let long = string.repeat("a", 300) <> string.repeat("🙂", 300)
  let cut = string.repeat("a", 300) <> string.repeat("🙂", 209) <> "..."
  assert descriptor(titled(long), cut, cut, long)
  // A link of the client's replaces a built-in's, which keeps its summary,
  // and the level is the run's severity.
  let url = "https://example.com/lint#echo"
  let summary = "An `echo` left outside `test/` and `dev/`."
  let own =
    rules.no_echo()
    |> rule.with_url(url)
    |> rule.with_severity(diagnostic.Error)
  assert descriptor(own, "Leftover `echo`", summary, summary <> "\\n\\n" <> url)
  assert string.contains(
    flat(log_of("", clean, [own])),
    "\"helpUri\": \""
      <> url
      <> "\",\"defaultConfiguration\": {\"level\": \"error\"}",
  )
}

pub fn help_uri_is_written_only_for_a_url_in_its_subset_test() {
  let rejected = [
    "https://example.test/lint/café", "ftp://example.test/lint",
    "https://example.test/%", "https://example.test/%G0",
    "https://example.test/[rule]", "https://example.test/docs#one#two",
    "https:///docs", "HTTPS://example.test/lint",
    "https://user@example.test/lint", "https://example.test/lint?rule=x",
    "https://example.test:/lint", "https://example.test/lint with space",
  ]
  let accepted = [
    "https://example.test", "http://example.test/",
    "https://example.test:8080/lint", "https://example.test/lint/caf%C3%A9",
    "https://example.test/lint#no-io", "https://example.test/a-b/c.d/e_f/g~h#",
  ]
  let has_help_uri = fn(url) {
    let log = log_of("", clean, [titled("Linked") |> rule.with_url(url)])
    assert string.contains(log, "\"text\": \"Linked\\n\\n" <> url <> "\"")
    string.contains(log, "\"helpUri\": \"" <> url <> "\"")
  }
  assert list.filter(rejected, has_help_uri) == []
  assert list.filter(accepted, fn(url) { !has_help_uri(url) }) == []
}

// Messages
//
// What a message says, and its braces.

// Every message doubles its braces and writes each `](` as `] (`, a `{` or
// a `(` that a combining accent follows included, on both targets, so no
// text is a link, numeric or URI, while other brackets and backslashes
// stay; the descriptor's texts keep theirs.
pub fn messages_double_braces_and_break_links_test() {
  let braces =
    rule.module("fixture/braces", title: "Braces {0} [x](1)")
    |> rule.with_context(initial: Nil)
    |> rule.on_module_end(fn(_context, _facts) {
      [
        rule.report(
          at: support.glance_span(clean, "main"),
          label: "A literal {0} for [item](7)",
        )
        |> rule.with_label(at: support.glance_span(clean, "1"), label: "}{")
        |> rule.with_message([
          "See [docs](https://example.com) and [more](\u{301}2).",
        ])
        |> rule.with_hint("Keep {\u{301}0}, [tools.grice], a lone ] and a \\."),
      ]
    })
    |> rule.build
  let log = log_of(ignore("fixture/braces", "Kept {0}."), clean, [braces])
  assert string.contains(
    log,
    "\"text\": \"A literal {{0}} for [item] (7)\\n\\nSee [docs] (https://example.com) and [more] (\u{301}2).\\n\\nHint: Keep {{\u{301}0}}, [tools.grice], a lone ] and a \\\\.\"",
  )
  assert string.contains(log, "\"text\": \"}}{{\"")
  assert string.contains(log, "Its reason: \\\"Kept {{0}}.\\\"")
  assert string.contains(log, "\"text\": \"Braces {0} [x](1)\"")
}

// Long texts are scanned in loops, which fit Node's stack: a valid URL
// with an 8,192-character path is all in `helpUri`, and a root and a label
// as long are written whole.
pub fn long_texts_are_written_whole_test() {
  let long = string.repeat("a", 8192)
  let url = "https://example.test/" <> long
  let outcome =
    execute(["--format", "sarif"], [
      fixture_rules.no_echo() |> rule.with_url(url),
    ])
  assert outcome.exit_code == 0
  assert string.contains(outcome.stdout, "\"helpUri\": \"" <> url <> "\"")
  let span = support.span_of(clean, "main")
  let #(project, linted) =
    support.run_showing("/" <> long, clean, [
      support.finding("fixture/at", span, long),
    ])
  let assert Ok(log) = sarif.run(project, linted, [], None)
  assert string.contains(
    log,
    "\"uri\": \"file:///" <> long <> "/src/app.gleam\"",
  )
  assert string.contains(log, "\"text\": \"" <> long <> "\"")
}

// A result with an empty label says its title.
pub fn an_unlabelled_result_says_its_title_test() {
  let unlabelled =
    support.on_module_end("fixture/unlabelled", fn(_facts) {
      [rule.report(at: support.glance_span(clean, "main"), label: "")]
    })
  assert string.contains(
    flat(log_of("", clean, [unlabelled])),
    "\"message\": {\"text\": \"Made in a test\"}",
  )
}

// Locations
//
// Regions in codepoints, without a leading byte order mark, and absolute
// file URIs.

pub fn regions_count_codepoints_after_a_byte_order_mark_test() {
  // U+1F642 is one codepoint and two UTF-16 units: `x` is at column 10.
  assert has_region(at(root, "pub fn main() {\n  \"🙂\" <> x\n}\n", "x"), #(
    2,
    10,
    2,
    11,
  ))
  // The mark's own parse error has an empty region at the start, a span
  // after it on line 1 starts a column earlier than the JSON's, and line 2
  // is as the JSON has it.
  let marked = "\u{FEFF}pub fn main() {\n  1\n}\n"
  assert has_region(log_of("", marked, []), #(1, 1, 1, 1))
  assert has_region(at(root, marked, "main"), #(1, 8, 1, 12))
  assert has_region(at(root, marked, "1"), #(2, 3, 2, 4))
  // An empty span at the end of a source that ends with a line break is
  // on its last line, after the break, which counts; a span that takes
  // the break ends at the start of the next line.
  let lf = "pub fn main() { 1 }\n"
  let crlf = "pub fn main() { 1 }\r\n"
  assert has_region(log_of("", "pub fn main() {\n", []), #(1, 17, 1, 17))
  assert has_region(at_span(root, lf, Span(20, 20)), #(1, 21, 1, 21))
  assert has_region(at_span(root, crlf, Span(21, 21)), #(1, 22, 1, 22))
  assert has_region(at(root, lf, "}\n"), #(1, 19, 2, 1))
}

// Each byte but `A-Z a-z 0-9 - . _ ~ /` is encoded, `$` included, which
// gleam_stdlib keeps on Erlang only, and empty and `.` segments are
// dropped.
pub fn file_uris_are_absolute_and_encoded_test() {
  let uri = fn(root, expected) {
    string.contains(at(root, clean, "main"), "\"uri\": \"" <> expected <> "\"")
  }
  assert uri(
    "/home/me/my app/50%/$5/#1/café",
    "file:///home/me/my%20app/50%25/%245/%231/caf%C3%A9/src/app.gleam",
  )
  assert uri("/home/me/./app//", "file:///home/me/app/src/app.gleam")
  // Erlang reads a `/` that a combining accent follows as one grapheme.
  assert uri(
    "/home/./\u{301}me//\u{301}app",
    "file:///home/%CC%81me/%CC%81app/src/app.gleam",
  )
  assert uri("/", "file:///src/app.gleam")
}

// Helpers
//
// The runs logged, and what's looked for in a log.

const root = "/home/me/app"

const clean = "pub fn main() {\n  1\n}\n"

const untyped = "pub fn f() { 1 + \"one\" }\n"

const echoes = "pub fn main() {\n  echo 1\n}\n"

// A finding of each rule, a suppression that hides nothing and a
// definition girard can't type.
const app =
  "pub fn main() {
  echo 1
}

// grice-ignore fixture/no-echo: Nothing here prints.
pub fn quiet() {
  1
}

pub fn skipped() {
  1 + \"one\"
}

pub fn pair(left, right) {
  #(left, right)
}
"

// An ignore of `code` whose path matches no file.
fn ignore(code: String, reason: String) -> String {
  "[[tools.grice.ignore]]\npaths = [\"src/old/**\"]\nrules = [\""
  <> code
  <> "\"]\nreason = \""
  <> reason
  <> "\"\n"
}

// The log of a run of `rules` over `src/app.gleam` holding `source`, with
// the `gleam.toml` text `toml`.
fn log_of(toml: String, source: String, rules: List(Rule)) -> String {
  let project =
    loader.Project(
      ..support.project(toml, [#("src/app.gleam", source)], []),
      root:,
    )
  let assert Ok(linted) = runner.run(project, rules)
  let assert Ok(log) = sarif.run(project, linted, rules, None)
  log
}

// The log of a run at `root` that found one warning at the first `needle`
// in `source`, or at `span`.
fn at(root: String, source: String, needle: String) -> String {
  at_span(root, source, support.span_of(source, needle))
}

fn at_span(root: String, source: String, span: diagnostic.Span) -> String {
  let #(project, linted) =
    support.run_showing(root, source, [
      support.finding("fixture/at", span, "Here"),
    ])
  let assert Ok(log) = sarif.run(project, linted, [], None)
  log
}

// The command line with `arguments` and `rules`, over a module with an
// `echo`.
fn execute(arguments: List(String), rules: List(Rule)) -> cli.Outcome {
  let project = support.project("", [#("src/app.gleam", echoes)], [])
  cli.execute(
    arguments,
    support.environment(root),
    fn(root, _scope) { Ok(loader.Project(..project, root:)) },
    rules,
    support.counting_sample(),
  )
}

// A rule titled `title` that reports nothing.
fn titled(title: String) -> Rule {
  rule.module("fixture/titled", title:)
  |> rule.with_context(initial: Nil)
  |> rule.build
}

// `log` without its indentation and line breaks, which never fall inside
// a JSON string.
fn flat(log: String) -> String {
  log |> string.split("\n") |> list.map(string.trim_start) |> string.concat
}

fn has_region(log: String, region: #(Int, Int, Int, Int)) -> Bool {
  let #(start_line, start_column, end_line, end_column) = region
  string.contains(
    flat(log),
    "\"region\": {\"startLine\": "
      <> int.to_string(start_line)
      <> ",\"startColumn\": "
      <> int.to_string(start_column)
      <> ",\"endLine\": "
      <> int.to_string(end_line)
      <> ",\"endColumn\": "
      <> int.to_string(end_column)
      <> "}",
  )
}
