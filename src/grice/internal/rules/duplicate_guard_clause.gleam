//// `grice_rules/duplicate-guard-clause`: a clause with a guard that an
//// earlier clause of its `case` repeats, so it never runs.
////
//// It reads a clause with a guard when one earlier clause has an equal
//// guard and, for each alternative of the later clause, an equal
//// alternative, as `clauses` compares them. The earlier clause matches
//// every value the later one does first, and a guard has no effects, so on
//// the same bindings it gives the same answer: the later clause never
//// runs. That takes comparing a value to run no code, as for every value
//// Gleam code makes; a foreign JavaScript value whose fields run code when
//// read, such as getters, can break it. A later clause without a guard
//// runs when the guard fails, so it isn't read.
////
//// It leaves alone a `case` whose subjects aren't all open, or with a
//// bit-array pattern, and a clause that might be unreachable, all as
//// `clauses` says, where the compiler may already report it. It's syntax
//// only, and skips the body of a function that an `@external` for the
//// project's target replaces.

import glance
import gleam/bool
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/set.{type Set}
import grice/facts.{type ModuleFacts, type Syntax}
import grice/internal/line_index
import grice/internal/rules/clauses.{type Normal, type Scope}
import grice/internal/rules/operands
import grice/rule.{type Report, type Rule}

const code = "grice_rules/duplicate-guard-clause"

/// The rule.
pub fn rule() -> Rule {
  rule.module(code, title: "A guarded clause that repeats an earlier one")
  |> clauses.build(
    initial: Nil,
    on_expression: fn(_, expression, scope, module_facts) {
      case expression {
        glance.Case(subjects:, clauses: [_, _, ..] as all, ..) -> #(
          Nil,
          check(scope, subjects, all, module_facts),
        )
        _ -> #(Nil, [])
      }
    },
    on_statement: fn(_, _) { Nil },
  )
}

// A later clause that repeats an earlier one.
type Repeat {
  Repeat(index: Int, later: glance.Clause, earlier: glance.Clause)
}

// The guarded clauses seen with one alternative and guard: the earliest,
// which a clause of one alternative reads, and all of them, for a clause
// of several.
type Seen {
  Seen(first: Int, indices: Set(Int))
}

fn check(
  scope: Scope,
  subjects: List(glance.Expression),
  all: List(glance.Clause),
  module_facts: ModuleFacts(Syntax),
) -> List(Report) {
  let repeats = repeats(all)
  use <- bool.guard(when: repeats == [], return: [])
  let indices = set.from_list(list.map(repeats, fn(repeat) { repeat.index }))
  clauses.unreachable_among(scope, subjects, all, indices)
  |> result.map(fn(unreachable) {
    repeats
    |> list.filter(fn(repeat) { !set.contains(unreachable, repeat.index) })
    |> list.map(report(_, module_facts))
  })
  |> result.unwrap([])
}

// What the read of a `case`'s clauses has found so far.
type Read {
  Read(
    // Each alternative of a guarded clause, with its guard.
    seen: Dict(#(Normal, Normal), Seen),
    // Each set of two or more alternatives, with their guard, that a
    // guarded clause had, and the earliest clause seen with all of them.
    together: Dict(Set(#(Normal, Normal)), Int),
    // The guarded clauses, by index.
    guarded: Dict(Int, glance.Clause),
    // The repeats, the last first.
    repeats: List(Repeat),
  )
}

// Each guarded clause of `all` that an earlier guarded clause
// repeats, with the first such clause, in order. Each alternative is
// normalised once, with its guard, and an earlier clause is found by
// looking each alternative up among those seen so far.
fn repeats(all: List(glance.Clause)) -> List(Repeat) {
  let start = Read(dict.new(), dict.new(), dict.new(), [])
  let read =
    list.index_fold(all, start, fn(read, clause, index) {
      case clause.guard {
        None -> read
        Some(guard) -> {
          let keys = keys(clause, guard)
          let found = earliest(read, keys)
          let repeats =
            {
              use found <- result.try(found)
              use earlier <- result.map(dict.get(read.guarded, found))
              [Repeat(index:, later: clause, earlier:), ..read.repeats]
            }
            |> result.unwrap(read.repeats)
          let seen =
            list.fold(keys, read.seen, fn(seen, key) {
              dict.upsert(seen, key, fn(found) {
                case found {
                  Some(Seen(first:, indices:)) ->
                    Seen(first:, indices: set.insert(indices, index))
                  None -> Seen(first: index, indices: set.from_list([index]))
                }
              })
            })
          // The earliest clause with all of `keys` is the one found, or
          // this one: any later one comes after it.
          let together = case keys {
            [_, _, ..] ->
              dict.insert(
                read.together,
                set.from_list(keys),
                result.unwrap(found, index),
              )
            [_] | [] -> read.together
          }
          let guarded = dict.insert(read.guarded, index, clause)
          Read(seen:, together:, guarded:, repeats:)
        }
      }
    })
  list.reverse(read.repeats)
}

// Each alternative of a guarded clause with its guard, normalised.
fn keys(
  clause: glance.Clause,
  guard: glance.Expression,
) -> List(#(Normal, Normal)) {
  list.map(clause.patterns, fn(alternative) {
    let #(patterns, renaming) = clauses.alternative(alternative)
    #(patterns, clauses.guard(guard, renaming))
  })
}

// The index of the earliest clause seen with every alternative of `keys`,
// a clause's alternatives, each with its guard: for one alternative, the
// earliest clause seen with it, and for several, the one remembered for
// the same alternatives, or else the earliest that every set holds.
fn earliest(read: Read, keys: List(#(Normal, Normal))) -> Result(Int, Nil) {
  use found <- result.try(list.try_map(keys, dict.get(read.seen, _)))
  case found {
    [Seen(first:, ..)] -> Ok(first)
    _ ->
      dict.get(read.together, set.from_list(keys))
      |> result.lazy_or(fn() { earliest_common(found) })
  }
}

// The least index that every one of `found` holds. None can be below the
// latest of their first indices, so that one is tried first; otherwise the
// smallest set is read once, keeping the least index the others hold.
fn earliest_common(found: List(Seen)) -> Result(Int, Nil) {
  let held = fn(index) {
    list.all(found, fn(seen) { set.contains(seen.indices, index) })
  }
  use latest <- result.try(
    list.map(found, fn(seen) { seen.first }) |> list.reduce(int.max),
  )
  use <- bool.guard(when: held(latest), return: Ok(latest))
  use smallest <- result.try(
    list.reduce(found, fn(smallest, seen) {
      case set.size(seen.indices) < set.size(smallest.indices) {
        True -> seen
        False -> smallest
      }
    }),
  )
  set.fold(smallest.indices, Error(Nil), fn(least, index) {
    case held(index), least {
      True, Ok(least) if least < index -> Ok(least)
      True, _ -> Ok(index)
      False, _ -> least
    }
  })
}

// Reports

fn report(repeat: Repeat, module_facts: ModuleFacts(Syntax)) -> Report {
  let Repeat(later:, earlier:, ..) = repeat
  let earlier_span = head(earlier)
  let line = int.to_string(line_of(module_facts, earlier_span.start))
  rule.report(at: head(later), label: "this clause never runs")
  |> rule.with_label(
    at: earlier_span,
    label: "this clause matches the same values first",
  )
  |> rule.with_message([
    "An earlier clause has the same patterns and the same guard. A guard has no effects, so on the same values it gives the same answer, and every value this clause would match reaches the earlier one first.",
  ])
  |> rule.with_hint(
    "Remove this clause: the clause on line "
    <> line
    <> " has the same patterns and guard, and comes first. "
    <> operands.annotate,
  )
}

// A guarded clause from its first pattern to the end of its guard.
fn head(clause: glance.Clause) -> glance.Span {
  let start = case clause.patterns {
    [[first, ..], ..] -> first.location.start
    _ -> clause.body.location.start
  }
  let end = case clause.guard {
    Some(guard) -> guard.location.end
    None -> clause.body.location.start
  }
  glance.Span(start:, end:)
}

// The 1-based line of `offset`, in glance's units. An offset that isn't
// one of the source's makes a span the runner rejects, so its line is
// never shown.
fn line_of(module_facts: ModuleFacts(Syntax), offset: Int) -> Int {
  let index = facts.line_index(module_facts)
  line_index.to_bytes(index, offset)
  |> result.map(line_index.line_number(index, _))
  |> result.unwrap(1)
}
