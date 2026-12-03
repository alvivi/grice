//// `grice_rules/constant-length-comparison`: a length compared with an Int
//// literal so that the result is the same whatever the length is.
////
//// A length is never negative, so with the length on the left, these are
//// always True: `>= 0`, and `>`, `>=` or `!=` a negative number; and these
//// always False: `< 0`, and `<`, `<=` or `==` a negative number. The
//// literal may be on either side, in any spelling `int_literal` reads, and
//// the comparison is turned so the length is on the left.
////
//// It's typed: a length is a call of `gleam/list.length`, `list.count`,
//// `gleam/string.length`, `string.byte_size`, `gleam/bit_array.byte_size`,
//// `gleam/dict.size` or `gleam/set.size`, with as many arguments as the
//// stdlib's function takes, by what girard resolved the call to, read in
//// every form `call` reads, and only where gleam_stdlib supplies the
//// module. Without an answer from girard, or where the module isn't the
//// stdlib's, it stays silent.
////
//// A comparison whose result depends on the length, such as `> 0`, `< 1`
//// or `== 3`, isn't read. Of those, the compiler and
//// no-length-for-emptiness report the emptiness checks of `list.length`
//// and `string.length`. It skips the body of a function that an
//// `@external` for the project's target replaces.

import glance
import gleam/bool
import gleam/list
import gleam/result
import grice/facts.{type ModuleFacts, type Typed}
import grice/internal/rules/call
import grice/internal/rules/int_literal
import grice/internal/rules/operands
import grice/rule.{type Report, type Rule}

const code = "grice_rules/constant-length-comparison"

/// The rule.
pub fn rule() -> Rule {
  rule.module(code, title: "A length comparison with a constant result")
  |> rule.typed
  |> operands.build(on_expression: check)
}

fn check(
  expression: glance.Expression,
  module_facts: ModuleFacts(Typed),
) -> List(Report) {
  case expression {
    glance.BinaryOperator(name: operator, left:, right:, location:) ->
      {
        use <- bool.guard(when: !is_comparison(operator), return: Error(Nil))
        use #(operator, length, value) <- result.try(oriented(
          operator,
          left,
          right,
        ))
        use always <- result.try(constant(operator, value))
        use length <- result.map(length_call(length, module_facts))
        [report(location, length, always)]
      }
      |> result.unwrap([])
    _ -> []
  }
}

fn is_comparison(operator: glance.BinaryOperator) -> Bool {
  case operator {
    glance.Eq
    | glance.NotEq
    | glance.LtInt
    | glance.LtEqInt
    | glance.GtInt
    | glance.GtEqInt -> True
    _ -> False
  }
}

// A comparison of an operand with an Int literal: the operator, turned so
// the operand is on its left, the operand and the literal's value.
fn oriented(
  operator: glance.BinaryOperator,
  left: glance.Expression,
  right: glance.Expression,
) -> Result(#(glance.BinaryOperator, glance.Expression, Int), Nil) {
  case int_literal.value(right), int_literal.value(left) {
    Ok(value), _ -> Ok(#(operator, left, value))
    Error(Nil), Ok(value) -> Ok(#(int_literal.mirror(operator), right, value))
    Error(Nil), Error(Nil) -> Error(Nil)
  }
}

// What `length <operator> value` always gives, for a length that is never
// negative, when it's the same for every length.
fn constant(operator: glance.BinaryOperator, value: Int) -> Result(Bool, Nil) {
  case operator {
    glance.GtEqInt if value <= 0 -> Ok(True)
    glance.GtInt if value < 0 -> Ok(True)
    glance.NotEq if value < 0 -> Ok(True)
    glance.LtInt if value <= 0 -> Ok(False)
    glance.LtEqInt if value < 0 -> Ok(False)
    glance.Eq if value < 0 -> Ok(False)
    _ -> Error(Nil)
  }
}

// A stdlib function that returns a length: its module and name, how many
// arguments it takes, how a call writes it through its module's default
// name, and what it measures.
type Length {
  Length(
    module: String,
    name: String,
    arity: Int,
    written: String,
    holder: String,
  )
}

const lengths = [
  Length("gleam/list", "length", 1, "list.length", "the list"),
  Length("gleam/list", "count", 2, "list.count", "the list"),
  Length("gleam/string", "length", 1, "string.length", "the string"),
  Length("gleam/string", "byte_size", 1, "string.byte_size", "the string"),
  Length(
    "gleam/bit_array",
    "byte_size",
    1,
    "bit_array.byte_size",
    "the bit array",
  ),
  Length("gleam/dict", "size", 1, "dict.size", "the dict"),
  Length("gleam/set", "size", 1, "set.size", "the set"),
]

// `expression` as a call of a length function of gleam_stdlib, with as
// many arguments as it takes.
fn length_call(
  expression: glance.Expression,
  module_facts: ModuleFacts(Typed),
) -> Result(Length, Nil) {
  use found <- result.try(call.read_stdlib(expression, module_facts))
  list.find(lengths, fn(length) {
    length.module == found.module
    && length.name == found.name
    && length.arity == list.length(found.arguments)
  })
}

fn report(span: glance.Span, length: Length, always: Bool) -> Report {
  let #(result, consequence) = case always {
    True -> #(
      "True",
      "asserting it checks nothing, and a condition on it always takes the same branch.",
    )
    False -> #(
      "False",
      "a condition on it always takes the same branch, and asserting it either always fails or checks nothing.",
    )
  }
  rule.report(at: span, label: "always " <> result)
  |> rule.with_message([
    "`"
    <> length.written
    <> "` never returns a negative number, so once it returns, this comparison is always "
    <> result
    <> " whatever "
    <> length.holder
    <> " holds: "
    <> consequence,
  ])
  |> rule.with_hint("Compare with the length you mean to check.")
}
