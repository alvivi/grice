//// `grice_rules/self-assigned-field`: a field of a record update set to
//// the value it already has, as in `Point(..point, x: point.x)`.
////
//// It reads an update `C(..b, f: b.f)` where `b` is a variable or a chain
//// of field accesses on one, such as `state.cursor`, and the field's value
//// is the same chain followed by the field's own label. A shorthand field,
//// `f:`, names the variable `f`, not `b.f`, so it isn't read. Each such
//// field is a finding.
////
//// `C` must be a constructor the module defines, written unqualified, so
//// the module's own types say how many fields it has, and the update must
//// give fewer: the compiler already reports an update that gives every
//// field. A constructor of another module is left alone, since a module's
//// facts don't say how many fields it has.
////
//// It's syntax only, and skips the body of a function that an `@external`
//// for the project's target replaces.

import glance
import gleam/bit_array
import gleam/bool
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import grice/facts.{type ModuleFacts, type Syntax}
import grice/internal/line_index
import grice/internal/rules/operands
import grice/rule.{type Report, type Rule}

const code = "grice_rules/self-assigned-field"

/// The rule.
pub fn rule() -> Rule {
  rule.module(code, title: "A field set to the value it has")
  |> operands.build(on_expression: check)
}

fn check(
  expression: glance.Expression,
  module_facts: ModuleFacts(Syntax),
) -> List(Report) {
  case expression {
    glance.RecordUpdate(module: None, constructor:, record:, fields:, ..) ->
      self_assigned(constructor, record, fields, module_facts)
    _ -> []
  }
}

// A finding for each field of the update that is set to the value it has,
// when the update gives fewer fields than its constructor, one of the
// module's, has.
fn self_assigned(
  constructor: String,
  record: glance.Expression,
  fields: List(glance.RecordUpdateField(glance.Expression)),
  module_facts: ModuleFacts(Syntax),
) -> List(Report) {
  {
    use names <- result.try(chain(record))
    let found =
      list.zip(fields, gaps(record, fields))
      |> list.filter_map(fn(entry) {
        let #(field, gap) = entry
        set_to_itself(field, names)
        |> result.map(fn(found) { #(found, gap) })
      })
    use <- bool.guard(when: found == [], return: Error(Nil))
    use count <- result.try(field_count(constructor, module_facts))
    use <- bool.guard(when: list.length(fields) >= count, return: Error(Nil))
    let every = list.length(found) == list.length(fields)
    Ok(
      list.map(found, fn(entry) {
        let #(#(label, value), gap) = entry
        report(gap, label, value, names, every, module_facts)
      }),
    )
  }
  |> result.unwrap([])
}

// Where each field's gap starts, in order: the source from the end of the
// item before it, the record after `..` or the previous field's value, up
// to its own value, which holds its label. A shorthand field holds no
// value, so the next field's gap holds it too.
fn gaps(
  record: glance.Expression,
  fields: List(glance.RecordUpdateField(glance.Expression)),
) -> List(Int) {
  let #(_end, starts) =
    list.fold(fields, #(record.location.end, []), fn(state, field) {
      let #(previous, starts) = state
      let end = case field.item {
        Some(value) -> value.location.end
        None -> previous
      }
      #(end, [previous, ..starts])
    })
  list.reverse(starts)
}

// The field's label and value when its value is `record`, a chain as
// `chain` writes it, followed by the field's own label.
fn set_to_itself(
  field: glance.RecordUpdateField(glance.Expression),
  record: String,
) -> Result(#(String, glance.Expression), Nil) {
  case field.item {
    Some(glance.FieldAccess(container:, label:, ..) as value)
      if label == field.label
    ->
      case chain(container) == Ok(record) {
        True -> Ok(#(label, value))
        False -> Error(Nil)
      }
    _ -> Error(Nil)
  }
}

// A variable or a chain of field accesses on one, as its text, such as
// `state.cursor`.
fn chain(expression: glance.Expression) -> Result(String, Nil) {
  case expression {
    glance.Variable(name:, ..) -> Ok(name)
    glance.FieldAccess(container:, label:, ..) ->
      chain(container) |> result.map(fn(text) { text <> "." <> label })
    _ -> Error(Nil)
  }
}

// How many fields the module's constructor `constructor` has.
fn field_count(
  constructor: String,
  module_facts: ModuleFacts(Syntax),
) -> Result(Int, Nil) {
  facts.module(module_facts).custom_types
  |> list.find_map(fn(custom_type) {
    list.find(custom_type.definition.variants, fn(variant) {
      variant.name == constructor
    })
  })
  |> result.map(fn(variant) { list.length(variant.fields) })
}

fn report(
  gap: Int,
  label: String,
  value: glance.Expression,
  record: String,
  every: Bool,
  module_facts: ModuleFacts(Syntax),
) -> Report {
  let hint = case every {
    True ->
      "The update makes a copy of `"
      <> record
      <> "`: where a new record isn't needed, use `"
      <> record
      <> "`. If the compiler then can't infer a type, annotate it."
    False ->
      "Remove `"
      <> label
      <> ": "
      <> record
      <> "."
      <> label
      <> "` from the update."
  }
  rule.report(
    at: field_span(gap, label, value, module_facts),
    label: "`" <> label <> "` already has this value",
  )
  |> rule.with_message([
    "`.."
    <> record
    <> "` already copies `"
    <> label
    <> "` from `"
    <> record
    <> "`, so setting it to `"
    <> record
    <> "."
    <> label
    <> "` changes nothing.",
  ])
  |> rule.with_hint(hint)
}

// The span of the field `label: value` whose gap, the source before its
// value back to the item before it, starts at `gap`: from its label to the
// end of its value. glance keeps no span for a field, so the label is
// found in the gap: with only a colon and whitespace between it and the
// value, and failing that, with comments there too. Where it can't be
// found either way, it's the value's span.
fn field_span(
  gap: Int,
  label: String,
  value: glance.Expression,
  module_facts: ModuleFacts(Syntax),
) -> glance.Span {
  let start =
    adjacent_label_start(gap, label, value, module_facts)
    |> result.lazy_or(fn() {
      label_start_across_comments(gap, label, value, module_facts)
    })
  glance.Span(
    start: result.unwrap(start, value.location.start),
    end: value.location.end,
  )
}

// Where the field's label starts when its gap ends in the comma before
// every field, the label and a colon, with only whitespace between them,
// and no `//` comes before that comma on its line, as the comma, label and
// colon may then all be a comment's: `// as before, x:`. A comment
// anywhere else there fails it too. The gap is read backward, byte by
// byte: its delimiters are ASCII, and so is the text from the label to the
// value, which is then as many units long as it has bytes.
fn adjacent_label_start(
  gap: Int,
  label: String,
  value: glance.Expression,
  module_facts: ModuleFacts(Syntax),
) -> Result(Int, Nil) {
  use bytes <- result.try(operands.bytes_of(
    module_facts,
    glance.Span(gap, value.location.start),
  ))
  let end = bit_array.byte_size(bytes)
  let colon = space_before(bytes, end)
  use <- bool.guard(
    when: byte_at(bytes, colon - 1) != Ok(58),
    return: Error(Nil),
  )
  let label_end = space_before(bytes, colon - 1)
  let label_start = label_end - string.byte_size(label)
  use <- bool.guard(
    when: bit_array.slice(bytes, label_start, string.byte_size(label))
      != Ok(bit_array.from_string(label)),
    return: Error(Nil),
  )
  let comma = space_before(bytes, label_start)
  use <- bool.guard(
    when: byte_at(bytes, comma - 1) != Ok(44) || marker_before(bytes, comma - 1),
    return: Error(Nil),
  )
  Ok(value.location.start - { end - label_start })
}

// Where the field's label starts when whitespace and the module's comments
// may stand between it, the colon and its value, in its gap.
fn label_start_across_comments(
  gap: Int,
  label: String,
  value: glance.Expression,
  module_facts: ModuleFacts(Syntax),
) -> Result(Int, Nil) {
  let code_end = code_end(module_facts, gap, _)
  use colon <- result.try(code_end(value.location.start))
  use <- bool.guard(
    when: !ends_with(module_facts, gap, colon, ":"),
    return: Error(Nil),
  )
  // The colon is one unit long on every target.
  use label_end <- result.try(code_end(colon - 1))
  use <- bool.guard(
    when: !ends_with(module_facts, gap, label_end, label),
    return: Error(Nil),
  )
  // A label is ASCII, so it's as many units long as it has bytes.
  Ok(label_end - string.byte_size(label))
}

// Where the code before `end` ends, from `start`, skipping whitespace and
// comments, in glance's units.
fn code_end(
  module_facts: ModuleFacts(Syntax),
  start: Int,
  end: Int,
) -> Result(Int, Nil) {
  use text <- result.try(operands.source_of(
    module_facts,
    glance.Span(start, end),
  ))
  let end =
    start + line_index.length(trim_end(text), in: line_index.tree_units())
  // A comment's text may end in whitespace, which the trim leaves out.
  let comment =
    list.find(facts.comments(module_facts), fn(comment) {
      start <= comment.span.start
      && comment.span.start < end
      && end <= comment.span.end
    })
  case comment {
    Ok(comment) -> code_end(module_facts, start, comment.span.start)
    Error(Nil) -> Ok(end)
  }
}

// Whether the source from `start` up to `end` ends with `suffix`, byte for
// byte.
fn ends_with(
  module_facts: ModuleFacts(Syntax),
  start: Int,
  end: Int,
  suffix: String,
) -> Bool {
  operands.source_of(module_facts, glance.Span(start, end))
  |> result.map(string.ends_with(_, suffix))
  |> result.unwrap(False)
}

// Reading source text
//
// The source is matched by codepoint or byte here, never by grapheme: on
// Erlang a search by grapheme, such as `string.contains`, misses an ASCII
// character that a combining mark follows, as in a comment whose `//` has
// U+0301 after it, which JavaScript finds. `string.ends_with` compares
// bytes on Erlang and code units on JavaScript, so it's exact.

// `text` without the whitespace it ends with: the ASCII whitespace the
// Gleam lexer skips between tokens.
fn trim_end(text: String) -> String {
  text
  |> string.to_utf_codepoints
  |> list.reverse
  |> list.drop_while(fn(codepoint) {
    case string.utf_codepoint_to_int(codepoint) {
      // A space, a tab, a line feed or a carriage return.
      32 | 9 | 10 | 13 -> True
      _ -> False
    }
  })
  |> list.reverse
  |> string.from_utf_codepoints
}

// The byte at `at`.
fn byte_at(bytes: BitArray, at: Int) -> Result(Int, Nil) {
  case bit_array.slice(bytes, at, 1) {
    Ok(<<byte>>) -> Ok(byte)
    _ -> Error(Nil)
  }
}

// Where the run of ASCII whitespace that ends at `at` starts.
fn space_before(bytes: BitArray, at: Int) -> Int {
  case byte_at(bytes, at - 1) {
    // A space, a tab, a line feed or a carriage return.
    Ok(32) | Ok(9) | Ok(10) | Ok(13) -> space_before(bytes, at - 1)
    _ -> at
  }
}

// Whether `//` comes before `at` on its line. A byte of a character
// outside ASCII is never an ASCII one, so the bytes are matched alone.
fn marker_before(bytes: BitArray, at: Int) -> Bool {
  case byte_at(bytes, at - 1), byte_at(bytes, at - 2) {
    Ok(10), _ | Error(Nil), _ -> False
    Ok(47), Ok(47) -> True
    _, _ -> marker_before(bytes, at - 1)
  }
}
