//// `grice_rules/constant-result-operation`: an operation whose result one
//// constant operand decides.
////
//// On every target it reads `e && False` and `False && e`, always False;
//// `e || True` and `True || e`, always True; and `!True` and `!False`.
//// `True` and `False` are read as written bare, which in code the compiler
//// accepts are Bool's. On a project whose target is Erlang, it also reads
//// `e * 0` and `0 * e`, always 0, with 0 an Int literal in any spelling
//// `int_literal` reads. On JavaScript an Int past about 1.8e308 is
//// Infinity, and Infinity times 0 is NaN, so the product isn't constant
//// there. Code of an Erlang project also built for JavaScript gets every
//// finding, and can see that difference.
////
//// `e` runs before the constant in `e && False`, `e || True`, `e * 0` and
//// `0 * e`, and never runs in `False && e` and `True || e`. A hint drops a
//// plain `e` and keeps one that runs code with `operands.keep_then`.
////
//// It's syntax only. It leaves every clause guard alone: on Erlang an
//// operand that raises in a guard makes the guard fail instead of
//// crashing, so `x *. x >. 0.0 || True` can be False there, and a guard
//// can't hold the block a hint would write. It skips the body of a
//// function that an `@external` for the project's target replaces.

import glance
import gleam/bool
import gleam/list
import gleam/option
import gleam/result
import gleam/set.{type Set}
import gleam/string
import grice/facts.{type ModuleFacts, type Syntax}
import grice/internal/rules/int_literal
import grice/internal/rules/operands
import grice/rule.{type Report, type Rule}
import grice/visit

const code = "grice_rules/constant-result-operation"

type Context {
  Context(
    // Whether the walk is in a body that an `@external` replaces.
    replaced: Bool,
    // The span of each operation the rule reads in the clause guards met
    // so far in the function. A span is whole, as nested operations can
    // start at the same place, as in `a && False && False`.
    in_guards: Set(glance.Span),
  )
}

/// The rule.
pub fn rule() -> Rule {
  rule.module(code, title: "An operation with a constant result")
  |> rule.with_context(initial: start())
  |> rule.on_function(fn(_context, function, module_facts) {
    let replaced = operands.is_replaced(function, facts.target(module_facts))
    #(Context(..start(), replaced:), [])
  })
  |> rule.on_function_exit(fn(_context, _function, _module_facts) {
    #(start(), [])
  })
  |> rule.on_expression(fn(context, expression, module_facts) {
    let target = facts.target(module_facts)
    case expression, context.replaced {
      _, True -> #(context, [])
      glance.Case(clauses:, ..), False -> #(
        note_guards(context, clauses, target),
        [],
      )
      _, False -> #(context, check(context, expression, target, module_facts))
    }
  })
  |> rule.build
}

fn start() -> Context {
  Context(replaced: False, in_guards: set.new())
}

// The context with the operations the rule reads in the guards of a
// `case`'s clauses, each guard walked once. The walk reaches a `case`
// before its guards.
fn note_guards(
  context: Context,
  clauses: List(glance.Clause),
  target: facts.Target,
) -> Context {
  let visitor =
    visit.new()
    |> visit.on_expression(fn(spans, expression) {
      case operation(expression, target) {
        Ok(_) -> set.insert(spans, expression.location)
        Error(Nil) -> spans
      }
    })
  let in_guards =
    clauses
    |> list.filter_map(fn(clause) { option.to_result(clause.guard, Nil) })
    |> list.fold(context.in_guards, fn(spans, guard) {
      visit.expression(guard, from: spans, with: visitor)
    })
  Context(..context, in_guards:)
}

// A finding for an operation with a constant result outside the guards.
fn check(
  context: Context,
  expression: glance.Expression,
  target: facts.Target,
  module_facts: ModuleFacts(Syntax),
) -> List(Report) {
  case operation(expression, target) {
    Error(Nil) -> []
    Ok(found) -> {
      use <- bool.guard(
        when: set.contains(context.in_guards, expression.location),
        return: [],
      )
      [report(expression.location, found, module_facts)]
    }
  }
}

// What an operation with a constant result is.
type Found {
  // An operation of `operand` and the constant that decides it, on the
  // `side` of the operand.
  Decided(operator: Operator, operand: glance.Expression, side: Side)
  // `!True`, when `value` is False, or `!False`, when it's True.
  Negated(value: Bool)
}

type Operator {
  // `&&` with `False`.
  And
  // `||` with `True`.
  Or
  // `*` with 0.
  Times
}

// Which side of the operator the operand is on.
type Side {
  Left
  Right
}

fn operation(
  expression: glance.Expression,
  target: facts.Target,
) -> Result(Found, Nil) {
  case expression, target {
    glance.BinaryOperator(name: glance.And, left:, right:, ..), _ ->
      decided(And, left, right, is_bool(_, "False"))
    glance.BinaryOperator(name: glance.Or, left:, right:, ..), _ ->
      decided(Or, left, right, is_bool(_, "True"))
    glance.BinaryOperator(name: glance.MultInt, left:, right:, ..), facts.Erlang
    ->
      decided(Times, left, right, fn(side) { int_literal.value(side) == Ok(0) })
    glance.NegateBool(value: glance.Variable(name: "True", ..), ..), _ ->
      Ok(Negated(False))
    glance.NegateBool(value: glance.Variable(name: "False", ..), ..), _ ->
      Ok(Negated(True))
    _, _ -> Error(Nil)
  }
}

// The operation when one of its sides is the constant that decides it,
// the right side first: in `False && False`, the operand is on the left.
fn decided(
  operator: Operator,
  left: glance.Expression,
  right: glance.Expression,
  is_constant: fn(glance.Expression) -> Bool,
) -> Result(Found, Nil) {
  case is_constant(right), is_constant(left) {
    True, _ -> Ok(Decided(operator:, operand: left, side: Left))
    False, True -> Ok(Decided(operator:, operand: right, side: Right))
    False, False -> Error(Nil)
  }
}

fn is_bool(expression: glance.Expression, name: String) -> Bool {
  case expression {
    glance.Variable(name: written, ..) -> written == name
    _ -> False
  }
}

// Reports

fn report(
  span: glance.Span,
  found: Found,
  module_facts: ModuleFacts(Syntax),
) -> Report {
  case found {
    Negated(value:) -> {
      let #(written, result) = case value {
        True -> #("!False", "True")
        False -> #("!True", "False")
      }
      rule.report(at: span, label: "always " <> result)
      |> rule.with_message(["`" <> written <> "` is always " <> result <> "."])
      |> rule.with_hint("Write `" <> result <> "`.")
    }
    Decided(operator:, operand:, side:) -> {
      let result = case operator {
        And -> "False"
        Or -> "True"
        Times -> "0"
      }
      rule.report(at: span, label: "always " <> result)
      |> rule.with_message([message(operator, side, result)])
      |> rule.with_hint(
        hint(operator, operand, side, result, module_facts) <> " " <> annotate,
      )
    }
  }
}

const annotate = "If the compiler then can't infer a type, annotate it."

fn message(operator: Operator, side: Side, result: String) -> String {
  case operator, side {
    And, Left | Or, Left ->
      "`"
      <> result
      <> "` on the right of `"
      <> symbol(operator)
      <> "` makes it always "
      <> result
      <> ": once the left side has run, the result is "
      <> result
      <> " whatever it gave."
    And, Right | Or, Right ->
      "`"
      <> result
      <> "` on the left of `"
      <> symbol(operator)
      <> "` makes it always "
      <> result
      <> ", and the right side never runs."
    Times, Left ->
      "On Erlang, where an Int has no bound, an Int times 0 is always 0: once the left side has run, the product is 0 whatever it gave."
    Times, Right ->
      "On Erlang, where an Int has no bound, 0 times an Int is always 0: once the right side has run, the product is 0 whatever it gave."
  }
}

// The replacement: the value where the operand never runs or is plain,
// and otherwise the operand kept, then the value.
fn hint(
  operator: Operator,
  operand: glance.Expression,
  side: Side,
  result: String,
  module_facts: ModuleFacts(Syntax),
) -> String {
  let replaced = case operator {
    And | Or -> "the `" <> symbol(operator) <> "`"
    Times -> "the product"
  }
  let runs = operator == Times || side == Left
  case runs, operands.is_plain(operand) {
    False, _ -> "The right side never runs: write `" <> result <> "`."
    True, True -> "Write `" <> result <> "` in place of " <> replaced <> "."
    True, False -> keep(operand, side, result, replaced, module_facts)
  }
}

// The edit that keeps an operand that runs code, then gives `result`:
// written out when the operand is on one line, and in words when it spans
// more, whose layout a hint can't show, or holds a backtick, which would
// end the code span the edit is written in.
fn keep(
  operand: glance.Expression,
  side: Side,
  result: String,
  replaced: String,
  module_facts: ModuleFacts(Syntax),
) -> String {
  let one_line =
    operands.source_of(module_facts, operand.location)
    |> result.try(fn(kept) {
      case breaks_the_edit(kept) {
        True -> Error(Nil)
        False -> Ok(kept)
      }
    })
  case one_line {
    Ok(kept) ->
      "Write `"
      <> operands.keep_then(kept, result)
      <> "` in place of "
      <> replaced
      <> ", so the "
      <> side_name(side)
      <> " side still runs."
    Error(Nil) ->
      "Write a block in place of "
      <> replaced
      <> " that keeps the "
      <> side_name(side)
      <> " side once, with `let _ =`, then gives `"
      <> result
      <> "`."
  }
}

// Whether `source` holds a line break or a backtick, found by codepoint:
// a combining mark after either makes a grapheme of the two, which a
// search by grapheme, as on Erlang, wouldn't find.
fn breaks_the_edit(source: String) -> Bool {
  source
  |> string.to_utf_codepoints
  |> list.any(fn(codepoint) {
    let code = string.utf_codepoint_to_int(codepoint)
    code == 10 || code == 96
  })
}

fn symbol(operator: Operator) -> String {
  case operator {
    And -> "&&"
    Or -> "||"
    Times -> "*"
  }
}

fn side_name(side: Side) -> String {
  case side {
    Left -> "left"
    Right -> "right"
  }
}
