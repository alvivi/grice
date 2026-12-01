//// Renders a run as a SARIF 2.1.0 log for GitHub code scanning: one run,
//// whose rules are the run's and then grice's own codes among the results.
//// A diagnostic with a location that isn't a coverage gap's is a result,
//// and every other one a notification of the run's one invocation, which
//// is successful only when the run has a result, no gap and no error among
//// its notifications. A run without a result has no `results` at all,
//// which SARIF reads as analysis that didn't happen.
////
//// Locations are absolute `file://` URIs with the JSON's codepoint ranges,
//// less a leading byte order mark. Messages double their braces and write
//// each `](` as `] (`, so no text reads as a placeholder or a link.

import gleam/bit_array
import gleam/bool
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import grice/diagnostic.{
  type Diagnostic, type Label, type Severity, type Span, Diagnostic,
}
import grice/internal/line_index.{type LineIndex, type Position, Position}
import grice/internal/loader.{type Project}
import grice/internal/path
import grice/internal/render/human.{
  type Checked, type RenderError, Located, Unlocated,
}
import grice/internal/render/json.{
  type Value, Array, Boolean, Number, Object, Text,
}
import grice/internal/runner.{type Linted}
import grice/internal/stats.{type Stats}
import grice/rule.{type Rule}
import grice/rules as grice_rules

// Logs
//
// A completed run's log and a failed run's, with their keys in a fixed
// order.

/// The log for a completed run of `project` with the rules it was given,
/// and the stats when they were asked for, or the first problem `human.check`
/// finds. The root must hold no `..`, which a file URI can't, and which
/// isn't resolved here.
pub fn run(
  project: Project,
  linted: Linted,
  rules: List(Rule),
  stats: Option(Stats),
) -> Result(String, RenderError) {
  use checked <- result.map(human.check(
    linted.diagnostics,
    loader.sources(project),
  ))
  let findings = list.filter_map(checked, finding)
  let notifications =
    list.filter(checked, fn(checked) { result.is_error(finding(checked)) })
  let codes = list.map(rules, rule.code)
  let own =
    findings
    |> list.map(fn(found) { found.diagnostic.code })
    |> list.unique
    |> list.filter(fn(code) { !list.contains(codes, code) })
  let indexes =
    list.append(codes, own)
    |> list.index_map(fn(code, index) { #(code, index) })
    |> dict.from_list
  let failed =
    list.any(notifications, fn(checked) {
      checked.diagnostic.severity == diagnostic.Error
    })
  print_log(
    list.append(
      list.map(rules, rule_descriptor(_, grice_rules.builtins())),
      list.filter_map(own, fn(code) {
        use found <- result.map(
          list.find(findings, fn(found) { found.diagnostic.code == code }),
        )
        let title = human.one_line(found.diagnostic.title)
        descriptor(code, title, title, None, found.diagnostic.severity)
      }),
    ),
    invocation: [
      #("executionSuccessful", Boolean(linted.coverage.gaps == [] && !failed)),
      #(
        "toolExecutionNotifications",
        Array(list.map(notifications, notification(_, project.root))),
      ),
      ..json.optional(
        "properties",
        option.map(stats, fn(stats) {
          Object([#("stats", json.stats_value(stats))])
        }),
      )
    ],
    results: [
      #(
        "results",
        Array(list.map(findings, result_value(_, project.root, indexes))),
      ),
    ],
  )
}

/// The log for a run that couldn't complete, with no rules, since the rule
/// set may be what's wrong: grice's own diagnostics saying why, as error
/// notifications with no location.
pub fn failure(diagnostics: List(Diagnostic)) -> String {
  let notifications =
    list.map(diagnostics, fn(found) {
      notification(
        Unlocated(Diagnostic(..found, severity: diagnostic.Error)),
        "",
      )
    })
  print_log(
    [],
    invocation: [
      #("executionSuccessful", Boolean(False)),
      #("toolExecutionNotifications", Array(notifications)),
    ],
    results: [],
  )
}

fn print_log(
  rules: List(Value),
  invocation invocation: List(#(String, Value)),
  results results: List(#(String, Value)),
) -> String {
  let driver =
    Object([
      #("name", Text("grice")),
      #("informationUri", Text("https://github.com/alvivi/grice")),
      #("rules", Array(rules)),
    ])
  let run =
    Object([
      #("tool", Object([#("driver", driver)])),
      #("invocations", Array([Object(invocation)])),
      #("columnKind", Text("unicodeCodePoints")),
      ..results
    ])
  json.print(
    Object([
      #("$schema", Text("https://json.schemastore.org/sarif-2.1.0.json")),
      #("version", Text("2.1.0")),
      #("runs", Array([run])),
    ]),
  )
}

// Rules
//
// The run's rules and grice's own codes, each with its texts and level.

// The full description is the catalogue's summary for a built-in, and the
// title for any other rule.
fn rule_descriptor(
  lint_rule: Rule,
  built_ins: List(grice_rules.Builtin),
) -> Value {
  let code = rule.code(lint_rule)
  let title = human.one_line(rule.title(lint_rule))
  let entry = list.find(built_ins, fn(entry) { rule.code(entry.rule) == code })
  let full = case rule.origin(lint_rule), entry {
    rule.BuiltIn, Ok(entry) -> entry.summary
    rule.BuiltIn, Error(Nil) | rule.Custom, _ -> title
  }
  descriptor(code, title, full, rule.url(lint_rule), rule.severity(lint_rule))
}

// `help` is the full description, never cut, and the URL as written, which
// is `helpUri` too when `is_help_uri` takes it.
fn descriptor(
  id: String,
  short: String,
  full: String,
  url: Option(String),
  severity: Severity,
) -> Value {
  let url = option.values([url])
  Object(
    list.flatten([
      [
        #("id", Text(id)),
        #("shortDescription", text(cut(short))),
        #("fullDescription", text(cut(full))),
        #("help", text(string.join([full, ..url], "\n\n"))),
      ],
      list.filter(url, is_help_uri)
        |> list.map(fn(uri) { #("helpUri", Text(uri)) }),
      [
        #(
          "defaultConfiguration",
          Object([#("level", Text(human.severity_name(severity)))]),
        ),
      ],
    ]),
  )
}

// GitHub takes descriptions of up to 1,024 characters. Half that, in
// codepoints, fits whether it counts codepoints or UTF-16 units.
fn cut(description: String) -> String {
  let codepoints = string.to_utf_codepoints(description)
  case list.length(codepoints) > 512 {
    True -> string.from_utf_codepoints(list.take(codepoints, 509)) <> "..."
    False -> description
  }
}

// Help URIs
//
// A deliberately small subset of the absolute URIs `helpUri` needs, since
// a full RFC 3986 check is a parser of its own and `uri.parse` differs
// between the targets: lowercase `http` or `https`, a host of ASCII
// letters, digits, `-` and `.` with an optional port, then a path and a
// fragment of unreserved characters and percent escapes. Every allowed
// character is ASCII, so any other fails however a target splits it.

const alphanumerics =
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"

const unreserved = alphanumerics <> "-._~"

fn is_help_uri(url: String) -> Bool {
  case url {
    "https://" <> rest | "http://" <> rest -> {
      let #(authority, rest) =
        list.split_while(string.to_graphemes(rest), fn(character) {
          character != "/" && character != "#"
        })
      let #(path, fragment) =
        list.split_while(rest, fn(character) { character != "#" })
      is_authority(authority)
      && is_escaped(path, unreserved <> "/")
      && is_escaped(list.drop(fragment, 1), unreserved)
    }
    _ -> False
  }
}

// A host, then an optional `:` and one or more digits.
fn is_authority(characters: List(String)) -> Bool {
  case list.split_while(characters, string.contains(alphanumerics <> "-.", _)) {
    #([_, ..], []) -> True
    #([_, ..], [":", ..port]) ->
      port != [] && list.all(port, string.contains("0123456789", _))
    _ -> False
  }
}

// Characters of `allowed` and percent escapes. It's a loop, each call in
// tail position, so a long URL fits Node's stack.
fn is_escaped(characters: List(String), allowed: String) -> Bool {
  case characters, accepted(characters, allowed) {
    [], _ -> True
    _, Ok(rest) -> is_escaped(rest, allowed)
    _, Error(Nil) -> False
  }
}

// What follows the character of `allowed` or the percent escape that
// `characters` starts with.
fn accepted(
  characters: List(String),
  allowed: String,
) -> Result(List(String), Nil) {
  let hex = string.contains("0123456789ABCDEFabcdef", _)
  case characters {
    ["%", high, low, ..rest] -> {
      use <- bool.guard(when: !hex(high) || !hex(low), return: Error(Nil))
      Ok(rest)
    }
    [character, ..rest] -> {
      use <- bool.guard(
        when: !string.contains(allowed, character),
        return: Error(Nil),
      )
      Ok(rest)
    }
    [] -> Error(Nil)
  }
}

// Results and notifications
//
// What the run found in the code, and what it says about itself.

// A result: a diagnostic with a location, checked against its source.
type Finding {
  Finding(
    diagnostic: Diagnostic,
    location: diagnostic.Location,
    source: LineIndex,
  )
}

// The codes coverage gaps carry, whose diagnostics are notifications even
// with a location.
const gap_codes = [
  "grice/parse-error", "grice/untyped-definition", "grice/uninferred-module",
  "grice/unavailable-import", "grice/missing-package",
  "grice/incomplete-project",
]

fn finding(checked: Checked) -> Result(Finding, Nil) {
  case checked {
    Located(diagnostic:, location:, source:) -> {
      use <- bool.guard(
        when: list.contains(gap_codes, diagnostic.code),
        return: Error(Nil),
      )
      Ok(Finding(diagnostic:, location:, source:))
    }
    Unlocated(..) -> Error(Nil)
  }
}

// The message says what's wrong at that place: the label, or the title when
// the label is empty. Every result's code has a descriptor, which
// `ruleIndex` names.
fn result_value(
  found: Finding,
  root: String,
  indexes: Dict(String, Int),
) -> Value {
  let Finding(diagnostic:, location:, source:) = found
  let head = case location.primary.message {
    "" -> human.one_line(diagnostic.title)
    label -> label
  }
  let uri = file_uri(root, location.path)
  let related =
    list.index_map(location.secondary, fn(label, index) {
      location_value(uri, label, source, Some(index + 1))
    })
  Object(
    list.flatten([
      [#("ruleId", Text(diagnostic.code))],
      json.optional(
        "ruleIndex",
        dict.get(indexes, diagnostic.code)
          |> option.from_result
          |> option.map(Number),
      ),
      [
        #("level", Text(human.severity_name(diagnostic.severity))),
        #("message", message([head, ..human.prose(diagnostic)])),
        #(
          "locations",
          Array([location_value(uri, location.primary, source, None)]),
        ),
      ],
      case related {
        [] -> []
        [_, ..] -> [#("relatedLocations", Array(related))]
      },
    ]),
  )
}

// No descriptor gives a notification's title, so its message starts with
// it, then the label when there's one.
fn notification(checked: Checked, root: String) -> Value {
  let diagnostic = checked.diagnostic
  let #(label, locations) = case checked {
    Located(location:, source:, ..) -> {
      let uri = file_uri(root, location.path)
      #(labelled(location.primary), [
        #(
          "locations",
          Array([location_value(uri, location.primary, source, None)]),
        ),
      ])
    }
    Unlocated(..) -> #([], [])
  }
  Object([
    #("level", Text(human.severity_name(diagnostic.severity))),
    #(
      "message",
      message(
        list.flatten([
          [human.one_line(diagnostic.title)],
          label,
          human.prose(diagnostic),
        ]),
      ),
    ),
    #("descriptor", Object([#("id", Text(diagnostic.code))])),
    ..locations
  ])
}

// Blocks separated by blank lines, unwrapped. SARIF reserves braces for
// placeholders, so each is doubled, and reads `[text](destination)` as a
// link, so each `](` is written `] (`, which no link has.
fn message(blocks: List(String)) -> Value {
  string.join(blocks, "\n\n")
  |> string.to_utf_codepoints
  |> list.map(fn(codepoint) { string.from_utf_codepoints([codepoint]) })
  |> escape([])
  |> text
}

// `characters`, each a codepoint, as on both targets, escaped after the
// reversed `done`, in a loop that fits a long message in Node's stack.
fn escape(characters: List(String), done: List(String)) -> String {
  case characters {
    [] -> string.concat(list.reverse(done))
    ["]", "(", ..rest] -> escape(rest, ["(", " ", "]", ..done])
    ["{", ..rest] -> escape(rest, ["{{", ..done])
    ["}", ..rest] -> escape(rest, ["}}", ..done])
    [character, ..rest] -> escape(rest, [character, ..done])
  }
}

fn text(text: String) -> Value {
  Object([#("text", Text(text))])
}

fn labelled(label: Label) -> List(String) {
  case label.message {
    "" -> []
    text -> [text]
  }
}

// Locations
//
// Absolute file URIs and codepoint regions.

/// A span's start and end as SARIF counts them: the JSON's 1-based lines
/// and codepoint columns, except that a byte order mark at the start of
/// the source doesn't count, and that an empty span at the end of a source
/// ending with a line break is a point on its last line, after the break.
pub fn region(source: LineIndex, span: Span) -> #(Position, Position) {
  let text = line_index.source(source)
  case
    span.start == span.end
    && string.ends_with(text, "\n")
    && span.end == string.byte_size(text)
  {
    True -> {
      let terminator = position(source, span.end - 1)
      let after = Position(..terminator, column: terminator.column + 1)
      #(after, after)
    }
    False -> #(position(source, span.start), position(source, span.end))
  }
}

// On line 1, a column after a leading byte order mark is one less, and a
// position inside the mark or at its end is column 1.
fn position(source: LineIndex, byte: Int) -> Position {
  let position = line_index.position(source, byte)
  case
    position.line,
    string.starts_with(line_index.source(source), "\u{FEFF}")
  {
    1, True -> Position(..position, column: int.max(1, position.column - 1))
    _, _ -> position
  }
}

// A location in the file at `uri`. A related one has its `id` and its
// label's message; a primary one neither, since its message is the
// result's. The region's end column is exclusive, as SARIF's is.
fn location_value(
  uri: String,
  label: Label,
  source: LineIndex,
  id: Option(Int),
) -> Value {
  let #(start, end) = region(source, label.span)
  let physical = #(
    "physicalLocation",
    Object([
      #("artifactLocation", Object([#("uri", Text(uri))])),
      #(
        "region",
        Object([
          #("startLine", Number(start.line)),
          #("startColumn", Number(start.column)),
          #("endLine", Number(end.line)),
          #("endColumn", Number(end.column)),
        ]),
      ),
    ]),
  )
  case id {
    Some(id) ->
      Object([
        #("id", Number(id)),
        physical,
        ..list.map(labelled(label), fn(text) { #("message", message([text])) })
      ])
    None -> Object([physical])
  }
}

// The file at `path`, relative to `root`, as a `file://` URI.
fn file_uri(root: String, path: String) -> String {
  "file://" <> encode(bit_array.from_string(path.absolute(path, in: root)), [])
}

// Each byte but those of `unreserved` and `/` as `%` and two uppercase hex
// digits, the same on both targets, which `uri.percent_encode` isn't, after
// the reversed `done`, in a loop. A byte past ASCII isn't a character of
// its own, so it's encoded.
fn encode(bytes: BitArray, done: List(String)) -> String {
  case bytes {
    <<byte, rest:bytes>> -> {
      let character = result.unwrap(bit_array.to_string(<<byte>>), "%")
      let encoded = case string.contains(unreserved <> "/", character) {
        True -> character
        False -> "%" <> bit_array.base16_encode(<<byte>>)
      }
      encode(rest, [encoded, ..done])
    }
    _ -> string.concat(list.reverse(done))
  }
}
