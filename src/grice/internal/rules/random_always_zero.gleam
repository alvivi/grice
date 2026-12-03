//// `grice_rules/random-always-zero`: a random number that is always 0.
////
//// It reads three forms: `int.random(1)`, which returns an Int from 0 up
//// to but not including 1; `int.random(0)`, which scales a random Float by
//// 0; and `float.truncate(float.random())`, which truncates a Float from
//// 0.0 up to but not including 1.0. `int.random`'s argument is an Int
//// literal of value 1 or 0 in any spelling `int_literal` reads, given as
//// its only argument, without a label, since its parameter has none.
////
//// It's typed: it finds `gleam/int.random`, `gleam/float.truncate` and
//// `gleam/float.random` by what girard resolved the calls to, reads them
//// in every form `call` reads, nested or piped, and only where
//// gleam_stdlib supplies the module. Older stdlib releases had a
//// two-argument `int.random(min, max)` with other bounds, which it doesn't
//// read. Without an answer from girard, or where the module isn't the
//// stdlib's, it stays silent. It skips the body of a function that an
//// `@external` for the project's target replaces.

import glance
import gleam/option.{None}
import gleam/result
import grice/facts.{type ModuleFacts, type Typed}
import grice/internal/rules/call
import grice/internal/rules/int_literal
import grice/internal/rules/operands
import grice/rule.{type Report, type Rule}

const code = "grice_rules/random-always-zero"

/// The rule.
pub fn rule() -> Rule {
  rule.module(code, title: "A random number that is always 0")
  |> rule.typed
  |> operands.build(on_expression: check)
}

fn check(
  expression: glance.Expression,
  module_facts: ModuleFacts(Typed),
) -> List(Report) {
  case expression {
    // Each form is a call of one argument, or a pipe.
    glance.Call(arguments: [_], ..)
    | glance.BinaryOperator(name: glance.Pipe, ..) ->
      always_zero(expression, module_facts)
      |> result.map(fn(form) { [report(expression.location, form)] })
      |> result.unwrap([])
    _ -> []
  }
}

// The forms of a random number that is always 0.
type Form {
  // `int.random(1)`.
  BelowOne
  // `int.random(0)`.
  ScaledByZero
  // `float.truncate(float.random())`.
  Truncated
}

fn always_zero(
  expression: glance.Expression,
  module_facts: ModuleFacts(Typed),
) -> Result(Form, Nil) {
  use found <- result.try(call.read_stdlib(expression, module_facts))
  case found {
    call.Call(
      module: "gleam/int",
      name: "random",
      arguments: [call.Argument(label: None, value:, ..)],
      ..,
    ) ->
      case int_literal.value(value) {
        Ok(1) -> Ok(BelowOne)
        Ok(0) -> Ok(ScaledByZero)
        _ -> Error(Nil)
      }
    call.Call(
      module: "gleam/float",
      name: "truncate",
      arguments: [call.Argument(value:, ..)],
      ..,
    ) ->
      case call.read_stdlib(value, module_facts) {
        Ok(call.Call(module: "gleam/float", name: "random", arguments: [], ..)) ->
          Ok(Truncated)
        _ -> Error(Nil)
      }
    _ -> Error(Nil)
  }
}

fn report(span: glance.Span, form: Form) -> Report {
  let #(message, hint) = case form {
    BelowOne -> #(
      "`int.random(1)` returns an Int from 0 up to, but not including, 1, so it's always 0.",
      "For 0 or 1, call `int.random(2)`.",
    )
    ScaledByZero -> #(
      "`int.random(0)` scales a random Float by 0, so it's always 0.",
      above_zero,
    )
    Truncated -> #(
      "`float.random()` returns a Float from 0.0 up to, but not including, 1.0, so truncating it always gives 0.",
      above_zero,
    )
  }
  rule.report(at: span, label: "always 0")
  |> rule.with_message([message])
  |> rule.with_hint(hint)
}

const above_zero =
  "For a random Int below n, call `int.random(n)` with n above 0."
