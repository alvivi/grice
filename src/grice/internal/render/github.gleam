//// Renders a run as GitHub Actions workflow commands, one per diagnostic,
//// which the runner turns into annotations on the files of a pull request,
//// then the human output's summary. A command's `file` is absolute, which
//// the runner makes relative to the workspace, it marks the lines from the
//// span's first to the line of its last byte, with the first column when
//// that's one line, and every value is escaped as the Actions toolkit
//// escapes it, so no text can end a command early or start another.

import gleam/int
import gleam/list
import gleam/option
import gleam/result
import gleam/string
import grice/diagnostic.{type Diagnostic, type Location, Diagnostic}
import grice/internal/line_index.{type LineIndex}
import grice/internal/loader.{type Project}
import grice/internal/path
import grice/internal/render/human.{
  type Checked, type RenderError, Located, Unlocated,
}
import grice/internal/render/sarif
import grice/internal/runner.{type Linted}

/// The commands for a completed run of `project`, then the summary, or the
/// first problem `human.check` finds.
pub fn run(project: Project, linted: Linted) -> Result(String, RenderError) {
  use checked <- result.map(human.check(
    linted.diagnostics,
    loader.sources(project),
  ))
  string.concat(list.map(checked, command(_, project.root)))
  <> human.summary(linted)
}

/// The commands for a run that couldn't complete, as errors with no
/// location, then the line `human.failure` ends with.
pub fn failure(diagnostics: List(Diagnostic)) -> String {
  diagnostics
  |> list.map(fn(found) {
    command(Unlocated(Diagnostic(..found, severity: diagnostic.Error)), "")
  })
  |> string.concat
  |> string.append(human.failure([], colour: False))
}

// The message is the label, the paragraphs and the hint, or the title when
// they have no visible text, then the rule's URL.
fn command(checked: Checked, root: String) -> String {
  let diagnostic = checked.diagnostic
  let #(properties, label) = case checked {
    Located(location:, source:, ..) -> #(
      location_properties(location, source, root),
      list.filter([location.primary.message], fn(label) { label != "" }),
    )
    Unlocated(..) -> #([], [])
  }
  let name = case diagnostic.severity {
    diagnostic.Error -> "error"
    diagnostic.Warning -> "warning"
    diagnostic.Note -> "notice"
  }
  let title = diagnostic.code <> ": " <> human.one_line(diagnostic.title)
  let body = list.append(label, human.prose(diagnostic))
  let body = case string.trim(string.concat(body)) {
    "" -> [human.one_line(diagnostic.title)]
    _ -> body
  }
  "::"
  <> name
  <> " "
  <> string.join(
    list.append(properties, ["title=" <> escape(title, property: True)]),
    ",",
  )
  <> "::"
  <> escape(
    string.join(list.append(body, option.values([diagnostic.url])), "\n\n"),
    property: False,
  )
  <> "\n"
}

// The start is SARIF's, without a byte order mark and with an empty span at
// the end of the file on its last line. A span's end is exclusive, so its
// last line is that of the byte before it.
fn location_properties(
  location: Location,
  source: LineIndex,
  root: String,
) -> List(String) {
  let span = location.primary.span
  let #(start, _end) = sarif.region(source, span)
  let end_line = case span.end > span.start {
    True -> line_index.line_number(source, span.end - 1)
    False -> start.line
  }
  let column = case end_line == start.line {
    True -> ["col=" <> int.to_string(start.column)]
    False -> []
  }
  [
    "file=" <> escape(path.absolute(location.path, in: root), property: True),
    "line=" <> int.to_string(start.line),
    ..list.append(column, ["endLine=" <> int.to_string(end_line)])
  ]
}

// As the toolkit's `escapeData`, or its `escapeProperty` for a property:
// `%`, CR and LF, and then `:` and `,` for a property. No replacement holds
// a character a later one replaces, so one pass gives the toolkit's text.
fn escape(text: String, property property: Bool) -> String {
  line_index.map_codepoints(text, fn(character) {
    case character, property {
      "%", _ -> "%25"
      "\r", _ -> "%0D"
      "\n", _ -> "%0A"
      ":", True -> "%3A"
      ",", True -> "%2C"
      _, _ -> character
    }
  })
}
