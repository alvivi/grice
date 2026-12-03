//// What the rules that claim what an expression gives share: the bodies
//// they skip, and how a hint keeps an operand it would drop.
////
//// A function with an `@external` attribute for the project's target has
//// a body only for the other target, if any. That body never runs on the
//// target grice lints for, and a claim about what it gives there may not
//// hold on the target it runs on, so these rules skip it. An `@external`
//// for the other target leaves the body to run on this one, and the rules
//// read it.
////
//// A hint that replaces an expression with its value drops the operands
//// the value doesn't need. An operand that is plain only reads values, so
//// dropping it changes nothing but what fixes a type. Any other operand
//// runs code, which may print, fail or loop, so a hint keeps it, exactly
//// as written, once and where it ran: `{ let _ = <operand> <value> }`.
//// Whether an operand is plain only ever changes a hint, never whether a
//// rule reports.

import glance
import gleam/list
import gleam/option
import gleam/result
import gleam/string
import grice/facts.{type ModuleFacts}
import grice/internal/line_index
import grice/rule.{type Report, type Rule}
import grice/visit

/// Whether an `@external` attribute for `target` replaces the body of
/// `function`, a top-level function.
pub fn is_replaced(
  function: glance.Definition(glance.Function),
  target: facts.Target,
) -> Bool {
  let wanted = case target {
    facts.Erlang -> "erlang"
    facts.JavaScript -> "javascript"
  }
  list.any(function.attributes, fn(attribute) {
    case attribute {
      glance.Attribute(
        name: "external",
        arguments: [glance.Variable(name:, ..), ..],
      ) -> name == wanted
      _ -> False
    }
  })
}

/// The module rule of `schema` that reports what `check` finds in each
/// expression, except in the body of a function that an `@external` for
/// the project's target replaces.
pub fn build(
  schema: rule.Schema(rule.ModuleForm, kind),
  on_expression check: fn(glance.Expression, ModuleFacts(kind)) -> List(Report),
) -> Rule {
  build_skipping(
    schema,
    skip: fn(function, module_facts) {
      is_replaced(function, facts.target(module_facts))
    },
    on_expression: check,
  )
}

/// The module rule of `schema` that reports what `check` finds in each
/// expression, except in the top-level functions that `skip` picks.
pub fn build_skipping(
  schema: rule.Schema(rule.ModuleForm, kind),
  skip skip: fn(glance.Definition(glance.Function), ModuleFacts(kind)) -> Bool,
  on_expression check: fn(glance.Expression, ModuleFacts(kind)) -> List(Report),
) -> Rule {
  schema
  // Whether the walk is in a function that `skip` picks.
  |> rule.with_context(initial: False)
  |> rule.on_function(fn(_skipped, function, module_facts) {
    #(skip(function, module_facts), [])
  })
  |> rule.on_function_exit(fn(_skipped, _function, _module_facts) {
    #(False, [])
  })
  |> rule.on_expression(fn(skipped, expression, module_facts) {
    case skipped {
      True -> #(skipped, [])
      False -> #(skipped, check(expression, module_facts))
    }
  })
  |> rule.build
}

// Plain operands

/// Whether `expression` only reads values: an Int, Float or String literal,
/// a variable, a field access or tuple index of a plain value, a tuple,
/// list, constructor call or record update of plain values, `!` or `-` of
/// a plain value, or an Int, Bool or comparison operator of plain values.
/// Anything else runs code: a call, a pipe, a block, a `case`, a function,
/// a bit array, whose segments hold expressions and can fail, `echo`,
/// `panic`, `todo`, Float arithmetic, which raises on Erlang when it
/// overflows, or `<>`, which raises on JavaScript for a string past its
/// length limit.
pub fn is_plain(expression: glance.Expression) -> Bool {
  case expression {
    glance.Int(..)
    | glance.Float(..)
    | glance.String(..)
    | glance.Variable(..) -> True
    glance.FieldAccess(container: value, ..)
    | glance.TupleIndex(tuple: value, ..)
    | glance.NegateInt(value:, ..)
    | glance.NegateBool(value:, ..) -> is_plain(value)
    glance.Tuple(elements:, ..) -> list.all(elements, is_plain)
    glance.List(elements:, rest:, ..) ->
      list.all(elements, is_plain) && option_is_plain(rest)
    // A shorthand field's value is the variable of its name.
    glance.Call(function:, arguments:, ..) ->
      is_constructor(function)
      && list.all(visit.field_items(arguments), is_plain)
    glance.RecordUpdate(record:, fields:, ..) ->
      is_plain(record)
      && list.all(fields, fn(field) { option_is_plain(field.item) })
    glance.BinaryOperator(name:, left:, right:, ..) ->
      is_plain_operator(name) && is_plain(left) && is_plain(right)
    glance.Block(..)
    | glance.Case(..)
    | glance.Fn(..)
    | glance.FnCapture(..)
    | glance.BitString(..)
    | glance.Echo(..)
    | glance.Panic(..)
    | glance.Todo(..) -> False
  }
}

fn option_is_plain(expression: option.Option(glance.Expression)) -> Bool {
  case expression {
    option.Some(expression) -> is_plain(expression)
    option.None -> True
  }
}

// Whether a callee names a constructor: a name, or a module's name, that
// starts with an uppercase letter, as only constructors' names do.
fn is_constructor(callee: glance.Expression) -> Bool {
  case callee {
    glance.Variable(name:, ..) | glance.FieldAccess(label: name, ..) ->
      is_uppercase(name)
    _ -> False
  }
}

fn is_uppercase(name: String) -> Bool {
  case string.pop_grapheme(name) {
    Ok(#(first, _rest)) -> string.lowercase(first) != first
    Error(Nil) -> False
  }
}

// Int and Bool operators, and comparisons. A pipe calls a function, Float
// arithmetic raises on Erlang when it overflows, and `<>` raises on
// JavaScript for a string past its length limit.
fn is_plain_operator(operator: glance.BinaryOperator) -> Bool {
  case operator {
    glance.And
    | glance.Or
    | glance.Eq
    | glance.NotEq
    | glance.LtInt
    | glance.LtEqInt
    | glance.LtFloat
    | glance.LtEqFloat
    | glance.GtEqInt
    | glance.GtInt
    | glance.GtEqFloat
    | glance.GtFloat
    | glance.AddInt
    | glance.SubInt
    | glance.MultInt
    | glance.DivInt
    | glance.RemainderInt -> True
    glance.Concatenate
    | glance.Pipe
    | glance.AddFloat
    | glance.SubFloat
    | glance.MultFloat
    | glance.DivFloat -> False
  }
}

/// The code that runs `operand`, the source of an operand that isn't
/// plain, then gives `value`, to write in place of the expression a hint
/// replaces: `{ let _ = <operand> <value> }`.
pub fn keep_then(operand: String, value: String) -> String {
  "{ let _ = " <> operand <> " " <> value <> " }"
}

/// The source at `span`, in glance's units, exactly as written.
pub fn source_of(
  module_facts: ModuleFacts(kind),
  span: glance.Span,
) -> Result(String, Nil) {
  bytes_of(module_facts, span) |> result.try(line_index.decode)
}

/// The bytes of the source at `span`, in glance's units: for a rule that
/// reads ASCII delimiters by byte.
pub fn bytes_of(
  module_facts: ModuleFacts(kind),
  span: glance.Span,
) -> Result(BitArray, Nil) {
  let index = facts.line_index(module_facts)
  use bytes <- result.try(
    line_index.span_to_bytes(index, span) |> result.replace_error(Nil),
  )
  line_index.slice_bytes(index, bytes.start, bytes.end)
}
