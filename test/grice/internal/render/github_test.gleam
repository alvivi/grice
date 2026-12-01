//// Tests for the GitHub output. A run with each kind of command and a run
//// without a result are snapshots. The rest pins what they show only in
//// passing: the escapes, the lines and column an annotation marks, and its
//// message when there's nothing but a title. The command line's tests
//// check the lines that close it.

import birdie
import gleam/list
import gleam/option.{Some}
import gleam/string
import grice/diagnostic.{type Diagnostic, Diagnostic, Span}
import grice/fixture_rules
import grice/internal/cli
import grice/internal/config
import grice/internal/loader
import grice/internal/render/github
import grice/internal/runner
import grice/rule
import grice/rules
import grice/support

// Runs
//
// A completed run and one without a result, whole.

// An error, a warning with its rule's URL, a note on a span over two
// lines, and an unused ignore, which has no location.
pub fn a_run_test() {
  let source =
    "pub fn main() {\n  echo 1\n}\n\npub fn skipped() {\n  1 + \"one\" }\n"
  let ignore =
    "[[tools.grice.ignore]]\npaths = [\"src/old/**\"]\nrules = [\"fixture/no-echo\"]\nreason = \"Printing is the point.\"\n"
  let project =
    loader.Project(
      ..support.project(ignore, [#("src/app.gleam", source)], []),
      root:,
    )
  let assert Ok(linted) =
    runner.run(project, [
      rules.no_echo(),
      fixture_rules.no_echo() |> rule.with_severity(diagnostic.Error),
      fixture_rules.discarded_result(),
    ])
  let assert Ok(output) = github.run(project, linted)
  birdie.snap(output, title: "github: a run")
}

// An invalid `gleam.toml` leaves the run without a result.
pub fn a_run_without_a_result_test() {
  let assert Error(problems) =
    config.parse("[tools.grice]\nincludes = [\"src/\"]\n")
  let outcome =
    cli.execute(
      ["--format", "github"],
      support.environment(root),
      fn(_root, _scope) { Error(loader.InvalidConfig(problems)) },
      [rules.no_echo()],
      support.counting_sample(),
    )
  birdie.snap(outcome.stdout, title: "github: a run without a result")
}

// Commands
//
// As the Actions toolkit escapes: the message's `%`, CR and LF, and a
// property's `:` and `,` too, a `:` that a combining accent follows
// included. An annotation marks the lines from the span's first to that of
// its last byte, with the first column, as SARIF counts it, when that's one
// line.

// A title is on one line before it's escaped, and a literal `%0A` is
// escaped as any `%`, so the command stays on one line.
pub fn values_are_escaped_as_the_toolkit_escapes_them_test() {
  let found =
    Diagnostic(
      ..at(clean, "main", "Here"),
      title: "Odd: 50%, really :\u{301}\r\nnext\rlast\nend",
      message: ["50%\r\nnext: a, b %0A"],
    )
  let annotated = output("/home/me/a,b:c%d\re\nf", clean, found)
  assert annotated
    == "::warning file=/home/me/a%2Cb%3Ac%25d%0De%0Af/src/app.gleam,line=1,col=8,endLine=1,title=fixture/at%3A Odd%3A 50%25%2C really %3A\u{301} next last end::Here%0A%0A50%25%0D%0Anext: a, b %250A\n1 warning in 1 module.\n"
  assert list.length(string.split(annotated, "\n")) == 3
  // Empty and `.` segments go, a combining accent after a `/` included.
  assert string.starts_with(
    output("/home/./\u{301}me//\u{301}app", clean, found),
    "::warning file=/home/\u{301}me/\u{301}app/src/app.gleam,",
  )
}

pub fn an_annotation_marks_the_lines_of_its_span_test() {
  let lines = fn(source, span) {
    command(root, source, support.finding("fixture/at", span, "Here"))
  }
  // A span that ends at the start of line 2 ends on line 1.
  let first = ",line=1,col=8,endLine=1,"
  assert string.contains(
    lines(clean, support.span_of(clean, "main() {\n")),
    first,
  )
  assert string.contains(lines(clean, Span(7, 7)), first)
  assert string.contains(
    lines(clean, support.span_of(clean, "main() {\n  1")),
    ",line=1,endLine=2,",
  )
  let marked = "\u{FEFF}" <> clean
  assert string.contains(lines(marked, support.span_of(marked, "main")), first)
  // An empty span at the end of a file that ends with a line break marks
  // its last line, after the break.
  let lf = "pub fn main() { 1 }\n"
  let crlf = "pub fn main() { 1 }\r\n"
  assert string.contains(lines(lf, Span(20, 20)), ",line=1,col=21,endLine=1,")
  assert string.contains(lines(crlf, Span(21, 21)), ",line=1,col=22,endLine=1,")
}

// With no visible text in its label, paragraphs or hint, the message is the
// title, and the URL still follows it.
pub fn a_message_falls_back_on_the_title_test() {
  let unlabelled = at(clean, "main", "")
  assert string.ends_with(command(root, clean, unlabelled), "::Made in a test")
  let empty =
    support.on_module_end("fixture/empty", fn(_facts) {
      [
        rule.report(at: support.glance_span(clean, "main"), label: "")
        |> rule.with_message([""]),
      ]
    })
  let project =
    loader.Project(
      ..support.project("", [#("src/app.gleam", clean)], []),
      root:,
    )
  let assert Ok(linted) = runner.run(project, [empty])
  let assert Ok(output) = github.run(project, linted)
  assert string.contains(output, "::Made in a test\n")
  assert string.ends_with(
    command(
      root,
      clean,
      Diagnostic(..unlabelled, url: Some("https://x.test/a")),
    ),
    "::Made in a test%0A%0Ahttps://x.test/a",
  )
}

// Helpers
//
// One diagnostic, as its command.

const root = "/home/me/app"

const clean = "pub fn main() {\n  1\n}\n"

// A warning at the first `needle` in `source`, labelled `label`.
fn at(source: String, needle: String, label: String) -> Diagnostic {
  support.finding("fixture/at", support.span_of(source, needle), label)
}

// The first command of a run at `root` over `source` that found `found`.
fn command(root: String, source: String, found: Diagnostic) -> String {
  let assert [command, ..] = string.split(output(root, source, found), "\n")
  command
}

// The output of a run at `root` over `source` that found `found`.
fn output(root: String, source: String, found: Diagnostic) -> String {
  let #(project, linted) = support.run_showing(root, source, [found])
  let assert Ok(output) = github.run(project, linted)
  output
}
