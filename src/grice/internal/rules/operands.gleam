//// What the rules that claim what an expression gives share: the bodies
//// they skip.
////
//// A function with an `@external` attribute for the project's target has
//// a body only for the other target, if any. That body never runs on the
//// target grice lints for, and a claim about what it gives there may not
//// hold on the target it runs on, so these rules skip it. An `@external`
//// for the other target leaves the body to run on this one, and the rules
//// read it.

import glance
import gleam/list
import grice/facts.{type ModuleFacts}
import grice/rule.{type Report, type Rule}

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
