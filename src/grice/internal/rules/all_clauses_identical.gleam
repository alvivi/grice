//// `grice_rules/all-clauses-identical`: a `case` of two or more clauses
//// that all give the same body, so it gives that value whichever clause
//// matches.
////
//// It reads a `case` whose clause bodies are all equal, as `clauses`
//// compares them, and it tests the bodies first, so the other checks run
//// only on a `case` it could report. Guards may differ: they have no
//// effects, and some clause matches. That takes comparing and hashing a
//// value to run no code, as for every value Gleam code makes; a foreign
//// JavaScript value whose fields run code when read, such as getters, can
//// break it. It leaves alone:
////
//// - a `case` with a guard that runs code, as `operands.is_plain` says:
////   on JavaScript, `<>` raises past V8's length limit and a bit array on
////   an Int it can't encode, so the guard can decide whether the `case`
////   gives its value at all;
//// - a body that uses a variable its clause binds, any use of the name
////   counting, a shorthand label `f:` included;
//// - a body that uses a variable the `case` matches on, `echo` around it
////   removed: a clause's pattern narrows its subject, so the same `r.value`
////   can read a field at another position in each clause, and not compile
////   outside the `case`;
//// - a body with an expression that carries where it is in the source,
////   `echo`, `panic`, `todo`, `assert` and `let assert`, or that makes a
////   function, `fn`, a capture and `use`, whose callback is one: two
////   functions made at two places differ on Erlang. So does a name read
////   as a value from a definition that may make one where it's read, as
////   girard's type tells, with no answer counting: a constructor with
////   fields, which the compiler makes a function of, and a constant or a
////   value imported unqualified whose type can hold a function, as the
////   compiler writes a constant out where it's read. A local and a
////   reference to a module's function are read as they are;
//// - a `case` whose subjects aren't all open, with a bit-array pattern, or
////   with a clause that might be unreachable, all as `clauses` says, where
////   the compiler may already report it.
////
//// The hint keeps each subject that isn't plain, once and in order, with
//// `operands.keep_each_then`, which puts a body that starts with `-` in a
//// block of its own, and says it in words where that code spans lines or
//// holds a carriage return or a backtick. Where every subject is plain,
//// the body alone is put in a block when it is a binary operator, a pipe
//// included, or starts with `-`, wherever the `case` is, as in its place
//// it could group otherwise or join the statement before; and when it is a
//// call and the `case` is a `use`'s function or a pipe's right side, where
//// Gleam would give the call the argument it gave the `case`. A `case`
//// that is the whole body of the callback of `dict.upsert`, on its only
//// parameter, has its own hint: `dict.insert` does it in one call. On
//// JavaScript that hint needs a body that runs no code, since the lookup
//// `dict.upsert` makes before the callback runs can raise; otherwise it's
//// the first hint. The rule is typed for that hint, which falls back to
//// the first without girard's answer or where gleam_stdlib doesn't supply
//// `gleam/dict`, and for the names a body reads from definitions; whether
//// it reports depends on types for those names alone. It skips the body of
//// a function that an `@external` for the project's target replaces.

import girard
import glance
import gleam/bool
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/set.{type Set}
import grice/facts.{type ModuleFacts, type Typed}
import grice/internal/rules/call
import grice/internal/rules/clauses.{type Scope}
import grice/internal/rules/operands
import grice/rule.{type Report, type Rule}
import grice/visit

const code = "grice_rules/all-clauses-identical"

/// The rule.
pub fn rule() -> Rule {
  rule.module(code, title: "A case whose clauses all give the same value")
  |> rule.typed
  |> clauses.build(
    initial: Met(upserts: set.new(), applied: set.new()),
    on_expression: fn(met, expression, scope, module_facts) {
      case expression {
        glance.Case(location:, subjects:, clauses: [first, ..rest])
          if rest != []
        -> #(
          met,
          check(location, subjects, first, rest, met, scope, module_facts),
        )
        glance.Call(..) -> #(
          Met(
            ..met,
            upserts: note_upsert(met.upserts, expression, module_facts),
          ),
          [],
        )
        glance.BinaryOperator(name: glance.Pipe, right:, ..) -> #(
          Met(
            upserts: note_upsert(met.upserts, expression, module_facts),
            applied: note_applied(met.applied, right),
          ),
          [],
        )
        _ -> #(met, [])
      }
    },
    on_statement: fn(met, statement) {
      case statement {
        glance.Use(function:, ..) ->
          Met(..met, applied: note_applied(met.applied, function))
        glance.Assignment(..) | glance.Assert(..) | glance.Expression(_) -> met
      }
    },
  )
}

// The `case` expressions the walk has met as parts of another expression
// or a statement, before it reaches them, by span.
type Met {
  Met(
    // Those that are the whole body of a `dict.upsert` callback, met at
    // the call.
    upserts: Set(glance.Span),
    // Those Gleam gives an argument to, as a call before it: the function
    // of a `use`, which gets the callback, and the right of a pipe, which
    // gets the left.
    applied: Set(glance.Span),
  )
}

// `applied` with `expression`, when it's a `case`.
fn note_applied(
  applied: Set(glance.Span),
  expression: glance.Expression,
) -> Set(glance.Span) {
  case expression {
    glance.Case(location:, ..) -> set.insert(applied, location)
    _ -> applied
  }
}

// A finding for a `case` at `location` whose clauses, `first` then
// `rest`, give the same body.
fn check(
  location: glance.Span,
  subjects: List(glance.Expression),
  first: glance.Clause,
  rest: List(glance.Clause),
  met: Met,
  scope: Scope,
  module_facts: ModuleFacts(Typed),
) -> List(Report) {
  // The roots first, which tell most bodies that differ apart without
  // normalising either, as a nested `case` would be normalised again for
  // each `case` around it.
  use <- bool.guard(
    when: !list.all(rest, fn(clause) {
      clauses.same_root(first.body, clause.body)
    }),
    return: [],
  )
  let shared = clauses.body(first.body)
  use <- bool.guard(
    when: !list.all(rest, fn(clause) { clauses.body(clause.body) == shared }),
    return: [],
  )
  let all = [first, ..rest]
  let body = read_body(first.body, scope)
  let uses_binding =
    list.any(all, fn(clause) {
      clause.patterns
      |> list.flatten
      |> list.flat_map(clauses.bound)
      |> list.any(set.contains(body.used, _))
    })
  use <- bool.guard(
    when: body.makes
      || list.any(clauses.subject_names(subjects), set.contains(body.used, _))
      || uses_binding
      || runs_a_guard(all)
      || list.any(body.definitions, makes_function(_, module_facts)),
    return: [],
  )
  let all_reachable =
    clauses.unreachable(scope, subjects, all)
    |> result.map(set.is_empty)
  use <- bool.guard(when: all_reachable != Ok(True), return: [])
  let end =
    list.last(subjects)
    |> result.map(fn(subject) { subject.location.end })
    |> result.unwrap(location.end)
  // On JavaScript, the lookup `dict.upsert` makes first can raise, as when
  // hashing a long list overflows the stack, so the upsert hint, which
  // runs the body before it, needs a body that runs no code there.
  let upsert =
    set.contains(met.upserts, location)
    && case facts.target(module_facts) {
      facts.Erlang -> True
      facts.JavaScript -> operands.is_plain(first.body)
    }
  let hint = case upsert {
    True ->
      "The callback gives the same value whether the key is in the dict or not: `dict.insert` sets that value in one call."
    False ->
      replace(
        subjects,
        first.body,
        set.contains(met.applied, location),
        module_facts,
      )
  }
  [
    rule.report(
      at: glance.Span(location.start, end),
      label: "every clause gives the same value",
    )
    |> rule.with_message([
      "Every clause of this `case` gives the same value, so it gives that value whichever clause matches, and its patterns and guards decide nothing.",
    ])
    |> rule.with_hint(hint <> " " <> operands.annotate),
  ]
}

// Whether a guard of `all` runs code, as `operands.is_plain` says: on
// JavaScript, `<>` raises past V8's length limit and a bit array on an Int
// it can't encode, so the guard can decide whether the `case` gives its
// value at all. It is read on every target, as code runs on every target.
fn runs_a_guard(all: List(glance.Clause)) -> Bool {
  list.any(all, fn(clause) {
    case clause.guard {
      Some(guard) -> !operands.is_plain(guard)
      None -> False
    }
  })
}

// What the rule reads of a clause body.
type Body {
  Body(
    // Whether it makes a function as written, or carries where it is in
    // the source.
    makes: Bool,
    // Every name it uses.
    used: Set(String),
    // The spans of the names it calls, which it doesn't read as values.
    callees: Set(glance.Span),
    // The names it reads as values from definitions, which make a function
    // where they're read when their type says so.
    definitions: List(Definition),
  )
}

// A name a body reads as a value from a definition.
type Definition {
  // A constructor, alone or after a module's name.
  ConstructorValue(span: glance.Span)
  // A lowercase name alone that can read a module constant or a value
  // imported unqualified.
  Value(span: glance.Span)
  // A lowercase name after a module's name.
  Qualified(span: glance.Span)
}

// What the rule reads of `body`, a clause body of a `case` the walk is at
// with `scope`. A pattern's bit-array sizes aren't walked, and can name a
// variable.
fn read_body(body: glance.Expression, scope: Scope) -> Body {
  let visitor =
    visit.new()
    |> visit.on_expression(fn(read, expression) {
      case expression {
        glance.Variable(location:, name:) -> {
          let read = Body(..read, used: set.insert(read.used, name))
          case
            set.contains(read.callees, location),
            operands.is_uppercase(name)
          {
            True, _ -> read
            False, True -> with_definition(read, ConstructorValue(location))
            False, False ->
              case clauses.may_read_definition(scope, name) {
                True -> with_definition(read, Value(location))
                False -> read
              }
          }
        }
        glance.FieldAccess(
          location:,
          container: glance.Variable(name: module, ..),
          label:,
        ) ->
          case
            clauses.names_module(scope, module)
            && !set.contains(read.callees, location)
          {
            True ->
              case operands.is_uppercase(label) {
                True -> with_definition(read, ConstructorValue(location))
                False -> with_definition(read, Qualified(location))
              }
            False -> read
          }
        // A shorthand field gives the variable of its label.
        glance.Call(function:, arguments:, ..) ->
          shorthands(
            Body(..read, callees: set.insert(read.callees, function.location)),
            arguments,
            scope,
          )
        glance.BinaryOperator(name: glance.Pipe, right:, ..) ->
          Body(..read, callees: set.insert(read.callees, right.location))
        glance.RecordUpdate(fields:, ..) ->
          list.fold(fields, read, fn(read, field) {
            case field.item {
              Some(_) -> read
              None -> shorthand(read, field.label, scope)
            }
          })
        glance.Echo(..)
        | glance.Panic(..)
        | glance.Todo(..)
        | glance.Fn(..)
        | glance.FnCapture(..) -> Body(..read, makes: True)
        glance.Int(..)
        | glance.Float(..)
        | glance.String(..)
        | glance.NegateInt(..)
        | glance.NegateBool(..)
        | glance.Block(..)
        | glance.Tuple(..)
        | glance.List(..)
        | glance.FieldAccess(..)
        | glance.TupleIndex(..)
        | glance.BitString(..)
        | glance.Case(..)
        | glance.BinaryOperator(..) -> read
      }
    })
    |> visit.on_statement(fn(read, statement) {
      case statement {
        glance.Use(..)
        | glance.Assert(..)
        | glance.Assignment(kind: glance.LetAssert(..), ..) ->
          Body(..read, makes: True)
        glance.Assignment(kind: glance.Let, ..) | glance.Expression(_) -> read
      }
    })
    |> visit.on_pattern(fn(read, pattern) {
      case pattern {
        glance.PatternBitString(segments:, ..) ->
          Body(
            ..read,
            used: list.fold(segments, read.used, fn(used, segment) {
              list.fold(segment.1, used, fn(used, option) {
                case option {
                  glance.SizeValueOption(size) -> size_names(size, used)
                  _ -> used
                }
              })
            }),
          )
        _ -> read
      }
    })
  let start =
    Body(makes: False, used: set.new(), callees: set.new(), definitions: [])
  visit.expression(body, from: start, with: visitor)
}

fn with_definition(read: Body, definition: Definition) -> Body {
  Body(..read, definitions: [definition, ..read.definitions])
}

// `read` with each shorthand field of `fields`, which gives the variable of
// its label.
fn shorthands(
  read: Body,
  fields: List(glance.Field(glance.Expression)),
  scope: Scope,
) -> Body {
  list.fold(fields, read, fn(read, field) {
    case field {
      glance.ShorthandField(label:, ..) -> shorthand(read, label, scope)
      glance.LabelledField(..) | glance.UnlabelledField(..) -> read
    }
  })
}

// `read` with the variable a shorthand field `label:` reads. It has no span
// of its own to ask its type at, so where it can read a definition, it
// counts as making a function.
fn shorthand(read: Body, label: String, scope: Scope) -> Body {
  Body(
    ..read,
    used: set.insert(read.used, label),
    makes: read.makes || clauses.may_read_definition(scope, label),
  )
}

// Whether reading `definition` makes a function where it's read, by its
// type, or might, where girard has no answer. The compiler makes one where
// a constructor with fields is read as a value, and writes a constant out
// where it's read, so a constant can hold one, in a field too. A
// reference to a module's function is the same wherever it's read.
fn makes_function(
  definition: Definition,
  module_facts: ModuleFacts(Typed),
) -> Bool {
  case definition {
    ConstructorValue(span:) ->
      case facts.type_of(module_facts, span) {
        Ok(girard.Fn(..)) | Error(_) -> True
        Ok(girard.Named(..)) | Ok(girard.Var(..)) | Ok(girard.Tuple(..)) ->
          False
      }
    Value(span:) -> may_hold_function(facts.type_of(module_facts, span))
    Qualified(span:) ->
      case facts.resolution_of(module_facts, span) {
        Ok(girard.ModuleFn(..)) -> False
        Ok(girard.RecordField(..))
        | Ok(girard.ModuleConstant(..))
        | Ok(girard.Constructor(..))
        | Ok(girard.LocalVariable(..))
        | Ok(girard.Unresolved(..))
        | Error(_) -> may_hold_function(facts.type_of(module_facts, span))
      }
  }
}

fn may_hold_function(type_: Result(girard.Type, facts.Unknown)) -> Bool {
  case type_ {
    Ok(type_) -> can_hold_function(type_)
    Error(_) -> True
  }
}

// Whether a value of `type_` can hold a function: any but a prelude type
// whose arguments can't, or a tuple of those. A custom type can, in a
// field, and so can a type variable.
fn can_hold_function(type_: girard.Type) -> Bool {
  case type_ {
    girard.Named(module: "gleam", arguments:, ..) ->
      list.any(arguments, can_hold_function)
    girard.Tuple(elements:) -> list.any(elements, can_hold_function)
    girard.Named(..) | girard.Fn(..) | girard.Var(..) -> True
  }
}

fn size_names(size: glance.BitArraySize, used: Set(String)) -> Set(String) {
  case size {
    glance.BitArraySizeVariable(name:, ..) -> set.insert(used, name)
    glance.BitArraySizeBinaryOperator(left:, right:, ..) ->
      size_names(right, size_names(left, used))
    glance.BitArraySizeBlock(inner:, ..) -> size_names(inner, used)
    glance.BitArraySizeInt(..) -> used
  }
}

// The hint

// The rewrite that drops the `case` for `body`: the body alone where every
// subject is plain, and otherwise a block that keeps each subject that
// runs code, once and in order, written out when `operands.inline_source`
// can write that code in a code span, and in words when it can't.
// `applied` is whether Gleam gives the `case` an argument, as a `use`'s
// function or a pipe's right side.
fn replace(
  subjects: List(glance.Expression),
  body: glance.Expression,
  applied: Bool,
  module_facts: ModuleFacts(Typed),
) -> String {
  let inline = fn(expression: glance.Expression) {
    operands.inline_source(module_facts, expression.location)
  }
  let kept = list.filter(subjects, fn(subject) { !operands.is_plain(subject) })
  use <- bool.lazy_guard(when: kept == [], return: fn() {
    alone(body, applied, module_facts)
  })
  // How the edit's closing words and the hint in words name the subjects
  // kept.
  let #(still_runs, keeps) = case kept, subjects {
    [_], [_] -> #("so its subject still runs.", "keeps its subject once,")
    [_], _ -> #(
      "so the subject that runs code still runs.",
      "keeps the subject that runs code once,",
    )
    _, _ -> #(
      "so the subjects that run code still run, in order.",
      "keeps each subject that runs code once, in order,",
    )
  }
  let written = {
    use kept <- result.try(list.try_map(kept, inline))
    use body <- result.map(inline(body))
    operands.keep_each_then(kept, body)
  }
  case written {
    Ok(edit) -> "Write `" <> edit <> "` in place of the case, " <> still_runs
    Error(Nil) ->
      "Write a block in place of the case that "
      <> keeps
      <> " with `let _ =`, then gives the body its clauses share."
  }
}

// The rewrite to the body alone, where every subject is plain. A body that
// is a binary operator, a pipe included, or starts with `-` is put in a
// block of its own, whatever holds the `case`: in its place, the body can
// group otherwise, as `2 * 1 + 2` does for `2 * case ..`, join the
// statement before, as `-n` does as a subtraction, or not parse, as an
// operator in a bit-array segment or a message after `as`. A block is an
// expression wherever a `case` is. So is a call where Gleam gives the
// `case` an argument, `applied`: in its place, the call would get it, so
// `use n <- make(7)` calls `make(7, fn(n) { .. })`, where the `case`
// gave its callback to what `make(7)` returns.
fn alone(
  body: glance.Expression,
  applied: Bool,
  module_facts: ModuleFacts(Typed),
) -> String {
  let grouped = case body {
    glance.BinaryOperator(..) -> True
    glance.Call(..) if applied -> True
    _ ->
      case operands.bytes_of(module_facts, body.location) {
        Ok(<<"-", _:bits>>) -> True
        _ -> False
      }
  }
  case grouped, operands.inline_source(module_facts, body.location) {
    False, _ -> "Replace the case with the body its clauses share."
    True, Ok(body) ->
      "Write `{ "
      <> body
      <> " }` in place of the case, so it groups as the case did."
    True, Error(Nil) ->
      "Replace the case with the body its clauses share, in a block of its own, so it groups as the case did."
  }
}

// The upsert form

// The upserts with the `case` that is the whole body of the `with`
// callback of `expression`, when it's a call of gleam_stdlib's
// `dict.upsert` whose callback takes one parameter and matches on it
// alone.
fn note_upsert(
  upserts: Set(glance.Span),
  expression: glance.Expression,
  module_facts: ModuleFacts(Typed),
) -> Set(glance.Span) {
  {
    use found <- result.try(call.read_stdlib(expression, module_facts))
    use <- bool.guard(
      when: found.module != "gleam/dict"
        || found.name != "upsert"
        || list.length(found.arguments) != 3,
      return: Error(Nil),
    )
    use with <- result.try(call.argument(
      found,
      ["in", "update", "with"],
      "with",
    ))
    callback_case(with.value)
  }
  |> result.map(set.insert(upserts, _))
  |> result.unwrap(upserts)
}

// The span of the `case` that is the whole body of `expression`, an
// anonymous function of one parameter, with that parameter its only
// subject.
fn callback_case(expression: glance.Expression) -> Result(glance.Span, Nil) {
  case expression {
    glance.Fn(
      arguments: [glance.FnParameter(name: glance.Named(parameter), ..)],
      body: [
        glance.Expression(glance.Case(
          location:,
          subjects: [glance.Variable(name: subject, ..)],
          ..,
        )),
      ],
      ..,
    )
      if subject == parameter
    -> Ok(location)
    _ -> Error(Nil)
  }
}
