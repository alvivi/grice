//// What the two rules that read a whole `case`, duplicate-guard-clause and
//// all-clauses-identical, need to know about it: when two of its parts are
//// the same code, whether the compiler can know the variant of each of its
//// subjects, and which of its clauses the compiler might report as
//// unreachable.
////
//// Equality.  Two alternatives, guards or bodies are equal when their
//// syntax trees are, with every span erased. An alternative's bound
//// variables are first renamed by the position of their first binding, and
//// its guard with them, so `Ok(n) if n > 0` equals `Ok(m) if m > 0`; a
//// variable the alternative doesn't bind, such as an outer one in a guard,
//// keeps its name, and a discard equals a discard whatever its name.
//// Literals and labelled arguments compare as written, so `0x1` and `1`
//// differ, as do `0.0` and `-0.0`, and arguments written in another order:
//// a missed finding, never a wrong one. A shorthand field, `f:`, in a
//// pattern or an expression, is the field `f: f` it stands for, so
//// `Point(x:, ..)` equals `Point(x: x, ..)`, and `Reading(value:)` equals
//// `Reading(value: value)`.
////
//// Open subjects.  The compiler knows the variant of some values: a
//// constructor however it's written, a value bound to one, a variable a
//// `let assert`, an `as` or an enclosing `case` narrowed. A rule that reads
//// a whole `case` reads it only when every subject is open, one whose
//// variant the compiler can't know:
////
//// - a call, direct or as the last step of a pipe, whose callee is a
////   lowercase name the top-level function never binds, a lowercase name
////   qualified with an imported module, or an open variable;
//// - a field access with a lowercase label whose container isn't the name
////   of an imported module;
//// - a binary operator other than a pipe, a `case`, or `!` or `-` of an
////   open value;
//// - a block of one expression that is open, or a tuple index of an open
////   value: a block with a statement before its last expression isn't
////   open, since that statement can bind or narrow what the expression
////   reads;
//// - a variable each binding of which, in the top-level function, is a
////   parameter, of the function, of an anonymous function or of a `use`
////   callback, or a variable of a `let` or clause pattern whose value is
////   open; and which is never narrowed: never bound by `as`, never the
////   value of a `let assert`, and never the subject of a `case` whose
////   clause body holds the one read, `echo` around it removed, as the
////   compiler removes it there.
////
//// Anything else isn't open: a literal, a constructor or record however
//// written, a record update, a tuple, a list, a bit array, a function, a
//// module constant, `echo`, `todo` and `panic`. Names are compared, not
//// bindings, so shadowing only closes a subject the compiler leaves open.
////
//// Unreachable clauses.  An alternative might be unreachable when it
//// overlaps an alternative of an earlier clause with no guard, or an
//// earlier alternative of its own clause, guard or not. Two alternatives
//// overlap unless they're shown disjoint at some position: Int or Float
//// literals of different values, `0.0` and `-0.0` counting as one, as the
//// compiler finds one after the other in some builds; strings and string
//// prefixes whose texts can't match the same string, compared as written,
//// escapes included, as the compiler compares them; constructors that name
//// different ones, resolved from the module's own types and its imports,
//// with their arguments compared by position when neither pattern labels
//// any and by label when both label all; and lists too short or too long
//// for each other. An overlap doesn't count where the earlier alternative
//// matches everything the later one does but at positions where it has an
//// Int, Float or String literal, or a prefix other than `""`, and the
//// later one a variable or a discard: finitely many literals never cover
//// every value. That is a superset of what the compiler reports. A `case`
//// with a bit-array pattern is left alone whole, since the compiler
//// reports a segment that can't match with no earlier clause.

import glance
import gleam/bool
import gleam/dict.{type Dict}
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set.{type Set}
import gleam/string
import grice/facts.{type ModuleFacts}
import grice/internal/rules/int_literal
import grice/internal/rules/operands
import grice/internal/type_names
import grice/rule.{type Report, type Rule}
import grice/visit

// The walk

/// What the walk knows where it is, in a top-level function whose body
/// runs: how each name of the function was bound and whether it's
/// narrowed, and what each name of the module's imports and types names.
pub opaque type Scope {
  Scope(
    module: Module,
    // Each name the function has bound so far: `True` while every binding
    // of it is open and nothing has narrowed it.
    names: Dict(String, Bool),
    // The `case` expressions around the walk, the innermost first.
    frames: List(Frame),
    // Where the walk is, in glance's units.
    position: Int,
  )
}

// A `case` around the walk.
type Frame {
  Frame(
    // The variables among its subjects, `echo` removed, which its clause
    // bodies see narrowed.
    subjects: Set(String),
    // Its clause bodies the walk hasn't left yet, in order.
    bodies: List(glance.Span),
  )
}

// What the names of a module's imports and types name.
type Module {
  Module(
    // Each name an import gives a module, and the module's path.
    modules: Dict(String, String),
    // Each unqualified name of a constructor, and the module and name it
    // resolves to: `Error(Nil)` when two definitions give it.
    constructors: Dict(String, Result(#(String, String), Nil)),
    // The lowercase names of the module's constants and of the values it
    // imports unqualified.
    values: Set(String),
  )
}

// The rule's context.
type Walk(state) {
  // Before the module's first function, whose imports and types aren't
  // read yet.
  Unread(state: state)
  // Outside the module's functions, or in one whose body an `@external` for
  // the project's target replaces.
  Outside(state: state, module: Module)
  // In a top-level function whose body runs.
  Inside(state: state, scope: Scope)
}

/// The module rule of `schema` that calls `check` on each expression of a
/// function body that runs, with the rule's own state, starting from
/// `initial`, and the scope there, before the expression's own bindings;
/// and `note` on each statement there, before its expressions, for what
/// the rule keeps of it. It skips the body of a function that an
/// `@external` for the project's target replaces.
pub fn build(
  schema: rule.Schema(rule.ModuleForm, kind),
  initial initial: state,
  on_expression check: fn(state, glance.Expression, Scope, ModuleFacts(kind)) ->
    #(state, List(Report)),
  on_statement note: fn(state, glance.Statement) -> state,
) -> Rule {
  schema
  |> rule.with_context(initial: Unread(initial))
  |> rule.on_function(fn(walk, function, module_facts) {
    let module = case walk {
      Unread(..) -> read_module(module_facts)
      Outside(module:, ..) -> module
      Inside(scope:, ..) -> scope.module
    }
    let walk = case operands.is_replaced(function, facts.target(module_facts)) {
      True -> Outside(walk.state, module)
      False -> Inside(walk.state, start(function, module))
    }
    #(walk, [])
  })
  |> rule.on_function_exit(fn(walk, _function, _module_facts) {
    case walk {
      Inside(state:, scope:) -> #(Outside(state, scope.module), [])
      Unread(..) | Outside(..) -> #(walk, [])
    }
  })
  |> rule.on_statement(fn(walk, statement, _module_facts) {
    case walk {
      Inside(state:, scope:) -> #(
        Inside(
          state: note(state, statement),
          scope: take_statement(scope, statement),
        ),
        [],
      )
      Unread(..) | Outside(..) -> #(walk, [])
    }
  })
  |> rule.on_expression(fn(walk, expression, module_facts) {
    case walk {
      Inside(state:, scope:) -> {
        let scope = advance(scope, expression.location.start)
        let #(state, reports) = check(state, expression, scope, module_facts)
        #(Inside(state:, scope: take_expression(scope, expression)), reports)
      }
      Unread(..) | Outside(..) -> #(walk, [])
    }
  })
  |> rule.build
}

/// The index of each clause of `clauses`, a `case` the walk is at matching
/// on `subjects`, that the compiler might report as unreachable; or
/// `Error(Nil)` when a rule leaves the whole `case` alone, where the
/// compiler may report it: a subject isn't open, or a pattern is a bit
/// array.
pub fn unreachable(
  scope: Scope,
  subjects: List(glance.Expression),
  clauses: List(glance.Clause),
) -> Result(Set(Int), Nil) {
  unreachable_of(scope, subjects, clauses, Every)
}

/// What `unreachable` gives, for the clauses at `indices` alone: each of
/// them that might be unreachable. The clauses past the last of them
/// aren't read, and the earlier ones only as far as the overlaps of those
/// at `indices` need.
pub fn unreachable_among(
  scope: Scope,
  subjects: List(glance.Expression),
  clauses: List(glance.Clause),
  indices: Set(Int),
) -> Result(Set(Int), Nil) {
  unreachable_of(scope, subjects, clauses, At(indices))
}

// The clauses whose reachability a rule asks about.
type Asked {
  // Every clause.
  Every
  // The clauses at these indices.
  At(indices: Set(Int))
}

fn unreachable_of(
  scope: Scope,
  subjects: List(glance.Expression),
  clauses: List(glance.Clause),
  asked: Asked,
) -> Result(Set(Int), Nil) {
  case
    list.all(subjects, is_open(scope, _)) && !has_bit_array_pattern(clauses)
  {
    True -> Ok(might_be_unreachable(scope.module, clauses, asked))
    False -> Error(Nil)
  }
}

/// Whether `name`, a lowercase name read as a value, can read one of the
/// module's constants or a value it imports unqualified, rather than a
/// local or one of the module's own functions. A local of the same name
/// may shadow it where it's read, which this doesn't tell.
pub fn may_read_definition(scope: Scope, name: String) -> Bool {
  set.contains(scope.module.values, name)
}

/// Whether `name` is the name an import gives a module. A local of the
/// same name may shadow it where it's read, which this doesn't tell.
pub fn names_module(scope: Scope, name: String) -> Bool {
  dict.has_key(scope.module.modules, name)
}

/// The variables among `subjects`, with any `echo` around them removed,
/// which the compiler sees narrowed in the clause bodies of their `case`.
pub fn subject_names(subjects: List(glance.Expression)) -> List(String) {
  list.filter_map(subjects, fn(subject) {
    case remove_echo(subject) {
      glance.Variable(name:, ..) -> Ok(name)
      _ -> Error(Nil)
    }
  })
}

// The scope at the start of `function`, whose parameters are open.
fn start(
  function: glance.Definition(glance.Function),
  module: Module,
) -> Scope {
  Scope(module:, names: dict.new(), frames: [], position: 0)
  |> bind_parameters(
    list.map(function.definition.parameters, fn(parameter) { parameter.name }),
  )
}

// The scope at `position`. Only a `case` around the walk reads where it
// is, so with none the scope stays as it is. The walk only moves forward,
// and while it is inside a `case`, it is inside the same clause body of
// each `case` around that one, so only the innermost one moves, and only
// once the walk leaves the body it's in.
fn advance(scope: Scope, position: Int) -> Scope {
  case scope.frames {
    [] -> scope
    [Frame(bodies: [body, ..], ..), ..] if body.end > position ->
      Scope(..scope, position:)
    frames -> Scope(..scope, frames: leave(frames, position), position:)
  }
}

// `frames` at `position`, past the clause bodies of the innermost `case`
// that end before it. A `case` whose last body ends before it is behind
// the walk, as nothing of a `case` follows its last body: it is dropped,
// and the next one out moves on in turn.
fn leave(frames: List(Frame), position: Int) -> List(Frame) {
  case frames {
    [] -> []
    [frame, ..outer] ->
      case list.drop_while(frame.bodies, fn(body) { body.end <= position }) {
        [] -> leave(outer, position)
        bodies -> [Frame(..frame, bodies:), ..outer]
      }
  }
}

// The scope with what `statement` binds and narrows. Only an assignment
// reads where the walk is, so only it advances: any other statement's
// expression advances when the walk reaches it.
fn take_statement(scope: Scope, statement: glance.Statement) -> Scope {
  case statement {
    glance.Assignment(location:, kind:, pattern:, value:, ..) -> {
      let scope = advance(scope, location.start)
      let scope = bind(scope, pattern, is_open(scope, value))
      case kind, remove_echo(value) {
        glance.LetAssert(..), glance.Variable(name:, ..) -> close(scope, name)
        glance.LetAssert(..), _ | glance.Let, _ -> scope
      }
    }
    glance.Use(patterns:, ..) ->
      list.fold(patterns, scope, fn(scope, parameter) {
        bind(scope, parameter.pattern, True)
      })
    glance.Assert(..) | glance.Expression(_) -> scope
  }
}

// The scope with what `expression` binds and narrows for what's inside it:
// an anonymous function's parameters, and a `case`'s clause patterns, its
// subjects narrowed in its clause bodies.
fn take_expression(scope: Scope, expression: glance.Expression) -> Scope {
  case expression {
    glance.Fn(arguments:, ..) ->
      bind_parameters(
        scope,
        list.map(arguments, fn(argument) { argument.name }),
      )
    glance.Case(subjects:, clauses:, ..) -> {
      let open = list.map(subjects, is_open(scope, _))
      let scope =
        clauses
        |> list.flat_map(fn(clause) { clause.patterns })
        |> list.fold(scope, fn(scope, alternative) {
          list.zip(alternative, open)
          |> list.fold(scope, fn(scope, entry) { bind(scope, entry.0, entry.1) })
        })
      let frame =
        Frame(
          subjects: set.from_list(subject_names(subjects)),
          bodies: list.map(clauses, fn(clause) { clause.body.location }),
        )
      Scope(..scope, frames: [frame, ..scope.frames])
    }
    glance.Int(..)
    | glance.Float(..)
    | glance.String(..)
    | glance.Variable(..)
    | glance.NegateInt(..)
    | glance.NegateBool(..)
    | glance.Block(..)
    | glance.Panic(..)
    | glance.Todo(..)
    | glance.Tuple(..)
    | glance.List(..)
    | glance.RecordUpdate(..)
    | glance.FieldAccess(..)
    | glance.Call(..)
    | glance.TupleIndex(..)
    | glance.FnCapture(..)
    | glance.BitString(..)
    | glance.BinaryOperator(..)
    | glance.Echo(..) -> scope
  }
}

// The scope with the parameters named `names`, which are open.
fn bind_parameters(scope: Scope, names: List(glance.AssignmentName)) -> Scope {
  list.fold(names, scope, fn(scope, name) {
    case name {
      glance.Named(name) -> bind_name(scope, name, True)
      glance.Discarded(_) -> scope
    }
  })
}

// The scope with the variables `pattern` binds, each open when `open` is
// and it isn't bound by `as`.
fn bind(scope: Scope, pattern: glance.Pattern, open: Bool) -> Scope {
  bindings(pattern)
  |> list.fold(scope, fn(scope, binding) {
    let #(name, by_as) = binding
    bind_name(scope, name, open && !by_as)
  })
}

fn bind_name(scope: Scope, name: String, open: Bool) -> Scope {
  let open = open && dict.get(scope.names, name) != Ok(False)
  Scope(..scope, names: dict.insert(scope.names, name, open))
}

fn close(scope: Scope, name: String) -> Scope {
  Scope(..scope, names: dict.insert(scope.names, name, False))
}

// Whether the compiler can't know the variant of `subject`, a `case`'s
// subject where the walk is.
fn is_open(scope: Scope, subject: glance.Expression) -> Bool {
  case subject {
    glance.Call(function:, ..) -> is_open_callee(scope, function)
    glance.BinaryOperator(name: glance.Pipe, right:, ..) ->
      case right {
        glance.Call(function:, ..) | glance.FnCapture(function:, ..) ->
          is_open_callee(scope, function)
        _ -> is_open_callee(scope, right)
      }
    glance.BinaryOperator(..) | glance.Case(..) -> True
    glance.FieldAccess(container:, label:, ..) ->
      !operands.is_uppercase(label) && !is_module(scope, container)
    glance.NegateInt(value:, ..)
    | glance.NegateBool(value:, ..)
    | glance.TupleIndex(tuple: value, ..) -> is_open(scope, value)
    // A statement before the last expression can bind or narrow what it
    // reads, which the walk hasn't seen yet.
    glance.Block(statements: [glance.Expression(only)], ..) ->
      is_open(scope, only)
    glance.Variable(name:, ..) -> is_open_variable(scope, name)
    glance.Int(..)
    | glance.Float(..)
    | glance.String(..)
    | glance.Block(..)
    | glance.Panic(..)
    | glance.Todo(..)
    | glance.Tuple(..)
    | glance.List(..)
    | glance.Fn(..)
    | glance.RecordUpdate(..)
    | glance.FnCapture(..)
    | glance.BitString(..)
    | glance.Echo(..) -> False
  }
}

fn is_open_callee(scope: Scope, callee: glance.Expression) -> Bool {
  case callee {
    glance.Variable(name:, ..) ->
      !operands.is_uppercase(name)
      && case dict.has_key(scope.names, name) {
        True -> is_open_variable(scope, name)
        False -> True
      }
    glance.FieldAccess(container: glance.Variable(name: module, ..), label:, ..) ->
      !operands.is_uppercase(label)
      && dict.has_key(scope.module.modules, module)
      && !dict.has_key(scope.names, module)
    _ -> False
  }
}

fn is_open_variable(scope: Scope, name: String) -> Bool {
  dict.get(scope.names, name) == Ok(True)
  && !list.any(scope.frames, fn(frame) {
    set.contains(frame.subjects, name)
    && case frame.bodies {
      [body, ..] -> body.start <= scope.position
      [] -> False
    }
  })
}

// Whether `expression` names an imported module.
fn is_module(scope: Scope, expression: glance.Expression) -> Bool {
  case expression {
    glance.Variable(name:, ..) -> dict.has_key(scope.module.modules, name)
    _ -> False
  }
}

// `expression` without the `echo`s around it: `r` for `echo r`.
fn remove_echo(expression: glance.Expression) -> glance.Expression {
  case expression {
    glance.Echo(expression: Some(inner), ..) -> remove_echo(inner)
    _ -> expression
  }
}

// Bindings

/// The names `pattern` binds.
pub fn bound(pattern: glance.Pattern) -> List(String) {
  list.map(bindings(pattern), fn(binding) { binding.0 })
}

// The names `pattern` binds, each with whether `as` binds it. A hand
// walk, not a visitor: it runs on every pattern of every function.
fn bindings(pattern: glance.Pattern) -> List(#(String, Bool)) {
  bindings_loop(pattern, [])
}

fn bindings_loop(
  pattern: glance.Pattern,
  found: List(#(String, Bool)),
) -> List(#(String, Bool)) {
  case pattern {
    glance.PatternInt(..)
    | glance.PatternFloat(..)
    | glance.PatternString(..)
    | glance.PatternDiscard(..) -> found
    glance.PatternVariable(name:, ..) -> [#(name, False), ..found]
    glance.PatternTuple(elements:, ..) ->
      list.fold(elements, found, fn(found, element) {
        bindings_loop(element, found)
      })
    glance.PatternList(elements:, tail:, ..) -> {
      let found =
        list.fold(elements, found, fn(found, element) {
          bindings_loop(element, found)
        })
      case tail {
        Some(tail) -> bindings_loop(tail, found)
        None -> found
      }
    }
    glance.PatternAssignment(pattern:, name:, ..) -> [
      #(name, True),
      ..bindings_loop(pattern, found)
    ]
    glance.PatternConcatenate(prefix_name:, rest_name:, ..) -> {
      let found = case prefix_name {
        Some(glance.Named(name)) -> [#(name, True), ..found]
        Some(glance.Discarded(_)) | None -> found
      }
      case rest_name {
        glance.Named(name) -> [#(name, False), ..found]
        glance.Discarded(_) -> found
      }
    }
    glance.PatternBitString(segments:, ..) ->
      list.fold(segments, found, fn(found, segment) {
        bindings_loop(segment.0, found)
      })
    glance.PatternVariant(arguments:, ..) ->
      list.fold(arguments, found, fn(found, argument) {
        case argument {
          glance.LabelledField(item:, ..) | glance.UnlabelledField(item:) ->
            bindings_loop(item, found)
          glance.ShorthandField(label:, ..) -> [#(label, False), ..found]
        }
      })
  }
}

// Whether any pattern of `clauses`, at any depth, is a bit array.
fn has_bit_array_pattern(clauses: List(glance.Clause)) -> Bool {
  let visitor = {
    use found, pattern <- visit.on_pattern(visit.new())
    case pattern {
      glance.PatternBitString(..) -> True
      glance.PatternInt(..)
      | glance.PatternFloat(..)
      | glance.PatternString(..)
      | glance.PatternDiscard(..)
      | glance.PatternVariable(..)
      | glance.PatternTuple(..)
      | glance.PatternList(..)
      | glance.PatternAssignment(..)
      | glance.PatternConcatenate(..)
      | glance.PatternVariant(..) -> found
    }
  }
  list.any(clauses, fn(clause) {
    list.any(clause.patterns, list.any(_, visit.pattern(_, False, visitor)))
  })
}

// The module

fn read_module(module_facts: ModuleFacts(kind)) -> Module {
  let module = facts.module(module_facts)
  let own = facts.module_name(module_facts)
  let local =
    list.fold(module.custom_types, dict.new(), fn(names, custom_type) {
      list.fold(custom_type.definition.variants, names, fn(names, variant) {
        give(names, variant.name, #(own, variant.name))
      })
    })
  let constants =
    list.map(module.constants, fn(constant) { constant.definition.name })
    |> set.from_list
  let #(modules, constructors, values) =
    list.fold(
      module.imports,
      #(dict.new(), local, constants),
      fn(state, import_) {
        let #(modules, constructors, values) = state
        let glance.Import(module: path, unqualified_values:, ..) =
          import_.definition
        let modules = case type_names.qualifier(import_.definition) {
          Ok(name) -> dict.insert(modules, name, path)
          Error(Nil) -> modules
        }
        let #(constructors, values) =
          list.fold(
            unqualified_values,
            #(constructors, values),
            fn(names, value) {
              let #(constructors, values) = names
              let local = option.unwrap(value.alias, value.name)
              case operands.is_uppercase(local) {
                True -> #(
                  give(constructors, local, #(path, value.name)),
                  values,
                )
                False -> #(constructors, set.insert(values, local))
              }
            },
          )
        #(modules, constructors, values)
      },
    )
  Module(modules:, constructors:, values:)
}

// The names with `name` resolved to `resolved`, unless something gave it
// already.
fn give(
  names: Dict(String, Result(#(String, String), Nil)),
  name: String,
  resolved: #(String, String),
) -> Dict(String, Result(#(String, String), Nil)) {
  case dict.has_key(names, name) {
    True -> dict.insert(names, name, Error(Nil))
    False -> dict.insert(names, name, Ok(resolved))
  }
}

// The module and name a constructor pattern names.
fn resolve(
  module: Module,
  qualifier: Option(String),
  name: String,
) -> Result(#(String, String), Nil) {
  case qualifier {
    Some(alias) ->
      dict.get(module.modules, alias) |> result.map(fn(path) { #(path, name) })
    None ->
      case dict.get(module.constructors, name) {
        Ok(resolved) -> resolved
        Error(Nil) ->
          case name {
            "True" | "False" | "Nil" | "Ok" | "Error" -> Ok(#("gleam", name))
            _ -> Error(Nil)
          }
      }
  }
}

// Equality

/// An alternative, a guard or a body, with every span erased, ready to
/// compare with `==`.
pub opaque type Normal {
  NormalPatterns(List(glance.Pattern))
  NormalExpression(glance.Expression)
}

/// How an alternative's bound variables are renamed: each to the position
/// of its first binding.
pub opaque type Renaming {
  Renaming(names: Dict(String, String))
}

/// The alternative `patterns`, one per subject, with its bound variables
/// renamed, and the renaming, for its guard.
pub fn alternative(patterns: List(glance.Pattern)) -> #(Normal, Renaming) {
  let #(names, patterns) = normal_patterns(ByPosition(dict.new()), patterns)
  let names = case names {
    ByPosition(renamed) -> renamed
    AsWritten -> dict.new()
  }
  #(NormalPatterns(patterns), Renaming(names))
}

/// A clause's guard, with its alternative's renaming.
pub fn guard(expression: glance.Expression, renaming: Renaming) -> Normal {
  NormalExpression(normal_expression(expression, renaming.names))
}

/// A clause's body.
pub fn body(expression: glance.Expression) -> Normal {
  NormalExpression(normal_expression(expression, dict.new()))
}

/// Whether two clause bodies have the same root: the same kind of
/// expression, with the same literal, name, operator, label or
/// constructor, and as many children. Bodies that `body` makes equal
/// always do, so bodies whose roots differ need no normalising to tell.
pub fn same_root(a: glance.Expression, b: glance.Expression) -> Bool {
  case a, b {
    glance.Int(value: a, ..), glance.Int(value: b, ..)
    | glance.Float(value: a, ..), glance.Float(value: b, ..)
    | glance.String(value: a, ..), glance.String(value: b, ..)
    | glance.Variable(name: a, ..), glance.Variable(name: b, ..)
    | glance.FieldAccess(label: a, ..), glance.FieldAccess(label: b, ..)
    | glance.RecordUpdate(constructor: a, ..),
      glance.RecordUpdate(constructor: b, ..)
    -> a == b
    glance.TupleIndex(index: a, ..), glance.TupleIndex(index: b, ..) -> a == b
    glance.BinaryOperator(name: a, ..), glance.BinaryOperator(name: b, ..) ->
      a == b
    glance.Block(statements: a, ..), glance.Block(statements: b, ..)
    | glance.Fn(body: a, ..), glance.Fn(body: b, ..)
    -> list.length(a) == list.length(b)
    glance.Tuple(elements: a, ..), glance.Tuple(elements: b, ..)
    | glance.List(elements: a, ..), glance.List(elements: b, ..)
    -> list.length(a) == list.length(b)
    glance.Call(arguments: a, ..), glance.Call(arguments: b, ..) ->
      list.length(a) == list.length(b)
    glance.Case(clauses: a, ..), glance.Case(clauses: b, ..) ->
      list.length(a) == list.length(b)
    glance.BitString(segments: a, ..), glance.BitString(segments: b, ..) ->
      list.length(a) == list.length(b)
    glance.NegateInt(..), glance.NegateInt(..)
    | glance.NegateBool(..), glance.NegateBool(..)
    | glance.Panic(..), glance.Panic(..)
    | glance.Todo(..), glance.Todo(..)
    | glance.FnCapture(..), glance.FnCapture(..)
    | glance.Echo(..), glance.Echo(..)
    -> True
    // Different kinds of expression, which are never equal.
    _, _ -> False
  }
}

const erased = glance.Span(0, 0)

// How a pattern's names are written.
type Names {
  // In an alternative: each name it binds so far, renamed by the position
  // of its first binding.
  ByPosition(renamed: Dict(String, String))
  // In a pattern inside an expression: as written, since it binds them for
  // code `normal_expression` doesn't rename.
  AsWritten
}

fn bind_normal(names: Names, name: String) -> #(Names, String) {
  case names {
    AsWritten -> #(names, name)
    ByPosition(renamed) ->
      case dict.get(renamed, name) {
        Ok(new) -> #(names, new)
        Error(Nil) -> {
          let new = "#" <> int.to_string(dict.size(renamed))
          #(ByPosition(dict.insert(renamed, name, new)), new)
        }
      }
  }
}

// A name a pattern reads, such as a bit-array segment's size, as `names`
// writes it.
fn read_normal(names: Names, name: String) -> String {
  case names {
    AsWritten -> name
    ByPosition(renamed) -> rename(renamed, name)
  }
}

fn normal_patterns(
  names: Names,
  patterns: List(glance.Pattern),
) -> #(Names, List(glance.Pattern)) {
  list.map_fold(patterns, names, normal_pattern)
}

fn normal_pattern(
  names: Names,
  pattern: glance.Pattern,
) -> #(Names, glance.Pattern) {
  case pattern {
    glance.PatternInt(value:, ..) -> #(names, glance.PatternInt(erased, value))
    glance.PatternFloat(value:, ..) -> #(
      names,
      glance.PatternFloat(erased, value),
    )
    glance.PatternString(value:, ..) -> #(
      names,
      glance.PatternString(erased, value),
    )
    glance.PatternDiscard(..) -> #(names, glance.PatternDiscard(erased, ""))
    glance.PatternVariable(name:, ..) -> {
      let #(names, name) = bind_normal(names, name)
      #(names, glance.PatternVariable(erased, name))
    }
    glance.PatternTuple(elements:, ..) -> {
      let #(names, elements) = normal_patterns(names, elements)
      #(names, glance.PatternTuple(erased, elements))
    }
    glance.PatternList(elements:, tail:, ..) -> {
      let #(names, elements) = normal_patterns(names, elements)
      let #(names, tail) = case tail {
        Some(tail) -> {
          let #(names, tail) = normal_pattern(names, tail)
          #(names, Some(tail))
        }
        None -> #(names, None)
      }
      #(names, glance.PatternList(erased, elements, tail))
    }
    glance.PatternAssignment(pattern:, name:, ..) -> {
      let #(names, pattern) = normal_pattern(names, pattern)
      let #(names, name) = bind_normal(names, name)
      #(names, glance.PatternAssignment(erased, pattern, name))
    }
    glance.PatternConcatenate(prefix:, prefix_name:, rest_name:, ..) -> {
      let #(names, prefix_name) = case prefix_name {
        Some(name) -> {
          let #(names, name) = normal_assignment_name(names, name)
          #(names, Some(name))
        }
        None -> #(names, None)
      }
      let #(names, rest_name) = normal_assignment_name(names, rest_name)
      #(
        names,
        glance.PatternConcatenate(erased, prefix, prefix_name, rest_name),
      )
    }
    glance.PatternBitString(segments:, ..) -> {
      let #(names, segments) =
        list.map_fold(segments, names, fn(names, segment) {
          let #(pattern, options) = segment
          let #(names, pattern) = normal_pattern(names, pattern)
          let size = normal_size(_, names)
          #(names, #(pattern, list.map(options, map_size(_, size))))
        })
      #(names, glance.PatternBitString(erased, segments))
    }
    glance.PatternVariant(module:, constructor:, arguments:, with_spread:, ..) -> {
      let #(names, arguments) =
        list.map_fold(arguments, names, fn(names, argument) {
          case argument {
            glance.LabelledField(label:, item:, ..) -> {
              let #(names, item) = normal_pattern(names, item)
              #(names, glance.LabelledField(label, erased, item))
            }
            glance.ShorthandField(label:, ..) -> {
              let #(names, name) = bind_normal(names, label)
              #(
                names,
                glance.LabelledField(
                  label,
                  erased,
                  glance.PatternVariable(erased, name),
                ),
              )
            }
            glance.UnlabelledField(item:) -> {
              let #(names, item) = normal_pattern(names, item)
              #(names, glance.UnlabelledField(item))
            }
          }
        })
      #(
        names,
        glance.PatternVariant(
          erased,
          module,
          constructor,
          arguments,
          with_spread,
        ),
      )
    }
  }
}

fn normal_assignment_name(
  names: Names,
  name: glance.AssignmentName,
) -> #(Names, glance.AssignmentName) {
  case name {
    glance.Named(name) -> {
      let #(names, name) = bind_normal(names, name)
      #(names, glance.Named(name))
    }
    glance.Discarded(_) -> #(names, glance.Discarded(""))
  }
}

// A bit-array segment's option, with `with` applied to its size, and a
// shorthand size of zero, `n:0` or `n:-0`, as `0`: glance reads that size
// with `int.parse`, which gives `-0` as a negative zero on JavaScript,
// equal to `0` but hashed apart from it in a dict or a set.
fn map_size(
  option: glance.BitStringSegmentOption(size),
  with: fn(size) -> size,
) -> glance.BitStringSegmentOption(size) {
  case option {
    glance.SizeValueOption(size) -> glance.SizeValueOption(with(size))
    // `== 0` holds for a negative zero too on JavaScript. A pattern of
    // `0` would match it as well, but the compiler gives a `SizeOption(0)`
    // built in its arm as the value it matched, sign and all.
    glance.SizeOption(size) if size == 0 -> glance.SizeOption(0)
    glance.BytesOption
    | glance.IntOption
    | glance.FloatOption
    | glance.BitsOption
    | glance.Utf8Option
    | glance.Utf16Option
    | glance.Utf32Option
    | glance.Utf8CodepointOption
    | glance.Utf16CodepointOption
    | glance.Utf32CodepointOption
    | glance.SignedOption
    | glance.UnsignedOption
    | glance.BigOption
    | glance.LittleOption
    | glance.NativeOption
    | glance.SizeOption(_)
    | glance.UnitOption(_) -> option
  }
}

fn normal_size(size: glance.BitArraySize, names: Names) -> glance.BitArraySize {
  case size {
    glance.BitArraySizeInt(value:, ..) -> glance.BitArraySizeInt(erased, value)
    glance.BitArraySizeVariable(name:, ..) ->
      glance.BitArraySizeVariable(erased, read_normal(names, name))
    glance.BitArraySizeBinaryOperator(operator:, left:, right:, ..) ->
      glance.BitArraySizeBinaryOperator(
        erased,
        operator,
        normal_size(left, names),
        normal_size(right, names),
      )
    glance.BitArraySizeBlock(inner:, ..) ->
      glance.BitArraySizeBlock(erased, normal_size(inner, names))
  }
}

// `expression` with every span erased, and each variable of `renamed`
// renamed. Only a guard has a renaming, and a guard holds no pattern, no
// function and no `let`, so no name of its own shadows one of `renamed`.
fn normal_expression(
  expression: glance.Expression,
  renamed: Dict(String, String),
) -> glance.Expression {
  let normal = normal_expression(_, renamed)
  case expression {
    glance.Int(value:, ..) -> glance.Int(erased, value)
    glance.Float(value:, ..) -> glance.Float(erased, value)
    glance.String(value:, ..) -> glance.String(erased, value)
    glance.Variable(name:, ..) -> glance.Variable(erased, rename(renamed, name))
    glance.NegateInt(value:, ..) -> glance.NegateInt(erased, normal(value))
    glance.NegateBool(value:, ..) -> glance.NegateBool(erased, normal(value))
    glance.Block(statements:, ..) ->
      glance.Block(erased, list.map(statements, normal_statement(_, renamed)))
    glance.Panic(message:, ..) ->
      glance.Panic(erased, option.map(message, normal))
    glance.Todo(message:, ..) ->
      glance.Todo(erased, option.map(message, normal))
    glance.Tuple(elements:, ..) ->
      glance.Tuple(erased, list.map(elements, normal))
    glance.List(elements:, rest:, ..) ->
      glance.List(erased, list.map(elements, normal), option.map(rest, normal))
    glance.Fn(arguments:, return_annotation:, body:, ..) ->
      glance.Fn(
        erased,
        list.map(arguments, fn(argument) {
          glance.FnParameter(
            normal_assignment_name(AsWritten, argument.name).1,
            option.map(argument.type_, normal_type),
          )
        }),
        option.map(return_annotation, normal_type),
        list.map(body, normal_statement(_, renamed)),
      )
    glance.RecordUpdate(module:, constructor:, record:, fields:, ..) ->
      glance.RecordUpdate(
        erased,
        module,
        constructor,
        normal(record),
        list.map(fields, fn(field) {
          // A shorthand field gives the variable of its label.
          let item = case field.item {
            Some(item) -> normal(item)
            None -> glance.Variable(erased, rename(renamed, field.label))
          }
          glance.RecordUpdateField(field.label, Some(item))
        }),
      )
    glance.FieldAccess(container:, label:, ..) ->
      glance.FieldAccess(erased, normal(container), label)
    glance.Call(function:, arguments:, ..) ->
      glance.Call(erased, normal(function), normal_fields(arguments, renamed))
    glance.TupleIndex(tuple:, index:, ..) ->
      glance.TupleIndex(erased, normal(tuple), index)
    glance.FnCapture(label:, function:, arguments_before:, arguments_after:, ..) ->
      glance.FnCapture(
        erased,
        label,
        normal(function),
        normal_fields(arguments_before, renamed),
        normal_fields(arguments_after, renamed),
      )
    glance.BitString(segments:, ..) ->
      glance.BitString(
        erased,
        list.map(segments, fn(segment) {
          let #(value, options) = segment
          #(normal(value), list.map(options, map_size(_, normal)))
        }),
      )
    glance.Case(subjects:, clauses:, ..) ->
      glance.Case(
        erased,
        list.map(subjects, normal),
        list.map(clauses, fn(clause) {
          glance.Clause(
            list.map(clause.patterns, fn(alternative) {
              normal_patterns(AsWritten, alternative).1
            }),
            option.map(clause.guard, normal),
            normal(clause.body),
          )
        }),
      )
    glance.BinaryOperator(name:, left:, right:, ..) ->
      glance.BinaryOperator(erased, name, normal(left), normal(right))
    glance.Echo(expression:, message:, ..) ->
      glance.Echo(
        erased,
        option.map(expression, normal),
        option.map(message, normal),
      )
  }
}

fn rename(renamed: Dict(String, String), name: String) -> String {
  dict.get(renamed, name) |> result.unwrap(name)
}

fn normal_statement(
  statement: glance.Statement,
  renamed: Dict(String, String),
) -> glance.Statement {
  let normal = normal_expression(_, renamed)
  case statement {
    glance.Use(patterns:, function:, ..) ->
      glance.Use(
        erased,
        list.map(patterns, fn(parameter) {
          glance.UsePattern(
            normal_pattern(AsWritten, parameter.pattern).1,
            option.map(parameter.annotation, normal_type),
          )
        }),
        normal(function),
      )
    glance.Assignment(kind:, pattern:, annotation:, value:, ..) ->
      glance.Assignment(
        erased,
        case kind {
          glance.Let -> glance.Let
          glance.LetAssert(message:) ->
            glance.LetAssert(option.map(message, normal))
        },
        normal_pattern(AsWritten, pattern).1,
        option.map(annotation, normal_type),
        normal(value),
      )
    glance.Assert(expression:, message:, ..) ->
      glance.Assert(erased, normal(expression), option.map(message, normal))
    glance.Expression(expression) -> glance.Expression(normal(expression))
  }
}

// A call's or a capture's fields. A shorthand field gives the variable of
// its label.
fn normal_fields(
  fields: List(glance.Field(glance.Expression)),
  renamed: Dict(String, String),
) -> List(glance.Field(glance.Expression)) {
  list.map(fields, fn(field) {
    case field {
      glance.LabelledField(label:, item:, ..) ->
        glance.LabelledField(label, erased, normal_expression(item, renamed))
      glance.ShorthandField(label:, ..) ->
        glance.LabelledField(
          label,
          erased,
          glance.Variable(erased, rename(renamed, label)),
        )
      glance.UnlabelledField(item:) ->
        glance.UnlabelledField(normal_expression(item, renamed))
    }
  })
}

fn normal_type(type_: glance.Type) -> glance.Type {
  case type_ {
    glance.NamedType(name:, module:, parameters:, ..) ->
      glance.NamedType(erased, name, module, list.map(parameters, normal_type))
    glance.TupleType(elements:, ..) ->
      glance.TupleType(erased, list.map(elements, normal_type))
    glance.FunctionType(parameters:, return:, ..) ->
      glance.FunctionType(
        erased,
        list.map(parameters, normal_type),
        normal_type(return),
      )
    glance.VariableType(name:, ..) -> glance.VariableType(erased, name)
    glance.HoleType(name:, ..) -> glance.HoleType(erased, name)
  }
}

// Reachability

// The index of each clause of `clauses` that `asked` names and that might
// be unreachable: one with an alternative that overlaps an alternative of
// an earlier clause with no guard, or an earlier alternative of its own
// clause. Only a clause `asked` names is tested, and none past the last it
// names is read, so a long `case` after one asked clause costs one pass.
fn might_be_unreachable(
  module: Module,
  clauses: List(glance.Clause),
  asked: Asked,
) -> Set(Int) {
  let #(clauses, is_asked) = case asked {
    Every -> #(clauses, fn(_) { True })
    At(indices:) -> {
      let last = set.fold(indices, -1, int.max)
      #(list.take(clauses, last + 1), set.contains(indices, _))
    }
  }
  let none = Earlier(literals: set.new(), others: [])
  let #(_earlier, found) =
    list.index_fold(clauses, #(none, set.new()), fn(state, clause, index) {
      let #(earlier, found) = state
      let asked = is_asked(index)
      // A guarded clause that isn't asked about matters to no other.
      use <- bool.guard(when: !asked && clause.guard != None, return: state)
      let alternatives =
        list.map(clause.patterns, list.map(_, shape(_, module)))
      let unreachable =
        asked
        && {
          let #(_own, unreachable) =
            list.fold(alternatives, #(none, False), fn(state, alternative) {
              let #(own, unreachable) = state
              let unreachable =
                unreachable
                || overlapped(own, alternative)
                || overlapped(earlier, alternative)
              #(add(own, alternative), unreachable)
            })
          unreachable
        }
      let earlier = case clause.guard {
        None -> list.fold(alternatives, earlier, add)
        Some(_) -> earlier
      }
      let found = case unreachable {
        True -> set.insert(found, index)
        False -> found
      }
      #(earlier, found)
    })
  found
}

// The alternatives before the one being read: those of literals alone in
// a set by value, the others in a list. A literal overlaps only an equal
// literal or a pattern that isn't a literal, so a later alternative of
// literals and patterns that match anything finds its overlap in the set,
// and a long `case` of literals costs one lookup per alternative.
type Earlier {
  Earlier(literals: Set(List(Shape)), others: List(List(Shape)))
}

fn add(earlier: Earlier, alternative: List(Shape)) -> Earlier {
  case list.all(alternative, is_literal) {
    True ->
      Earlier(..earlier, literals: set.insert(earlier.literals, alternative))
    False -> Earlier(..earlier, others: [alternative, ..earlier.others])
  }
}

// Whether an overlap with an earlier alternative might make `later`
// unreachable. Against alternatives of literals alone, one of literals and
// patterns that match anything counts only where it is equal: elsewhere a
// literal differs, which is disjoint, or it matches anything where the
// earlier one has a literal, which doesn't count.
fn overlapped(earlier: Earlier, later: List(Shape)) -> Bool {
  list.any(earlier.others, counts(_, later))
  || case
    list.all(later, fn(shape) { shape == Anything || is_literal(shape) })
  {
    True -> set.contains(earlier.literals, later)
    False -> list.any(set.to_list(earlier.literals), counts(_, later))
  }
}

fn is_literal(shape: Shape) -> Bool {
  case shape {
    IntValue(_) | FloatValue(_) | StringValue(_) -> True
    Anything
    | PrefixValue(_)
    | OtherLiteral
    | Constructor(..)
    | TupleOf(_)
    | ListOf(..)
    | BitArray -> False
  }
}

// What a pattern can match, as far as telling two patterns apart goes.
type Shape {
  // Any value: a variable, a discard, or the prefix `""`.
  Anything
  IntValue(Int)
  // A Float's value, with `0.0` for `-0.0`: the compiler compares the two
  // equal but finds one after the other only in some builds, by how it
  // hashes them, so here they're one value, which never misses a clause
  // it can find unreachable.
  FloatValue(Float)
  // A string, or a prefix other than `""`, as written, escapes included,
  // as the compiler compares them.
  StringValue(String)
  PrefixValue(String)
  // An Int or Float literal whose value isn't read.
  OtherLiteral
  // A constructor, resolved to its module and name when it can be.
  Constructor(name: Result(#(String, String), Nil), arguments: Arguments)
  TupleOf(List(Shape))
  // A list's elements, and whether it has a tail, so it can be longer.
  ListOf(elements: List(Shape), tail: Bool)
  BitArray
}

// A constructor pattern's arguments.
type Arguments {
  // None labelled.
  Positional(List(Shape))
  // Each labelled.
  Labelled(Dict(String, Shape))
  // Some labelled.
  Mixed
}

fn shape(pattern: glance.Pattern, module: Module) -> Shape {
  case pattern {
    glance.PatternDiscard(..) | glance.PatternVariable(..) -> Anything
    glance.PatternInt(value:, ..) ->
      case int_literal.parse(value) {
        Ok(value) -> IntValue(value)
        Error(Nil) -> OtherLiteral
      }
    glance.PatternFloat(value:, ..) ->
      case float.parse(string.replace(value, "_", "")) {
        // `-0.0 == 0.0` is False on Erlang, which compares floats exactly,
        // but the ordering holds for both zeros on both targets.
        Ok(parsed) if parsed >=. 0.0 && parsed <=. 0.0 -> FloatValue(0.0)
        Ok(parsed) -> FloatValue(parsed)
        Error(Nil) -> OtherLiteral
      }
    glance.PatternString(value:, ..) -> StringValue(value)
    glance.PatternConcatenate(prefix: "", ..) -> Anything
    glance.PatternConcatenate(prefix:, ..) -> PrefixValue(prefix)
    glance.PatternAssignment(pattern:, ..) -> shape(pattern, module)
    glance.PatternTuple(elements:, ..) ->
      TupleOf(list.map(elements, shape(_, module)))
    glance.PatternList(elements:, tail:, ..) ->
      ListOf(list.map(elements, shape(_, module)), tail != None)
    glance.PatternBitString(..) -> BitArray
    glance.PatternVariant(module: qualifier, constructor:, arguments:, ..) ->
      Constructor(
        resolve(module, qualifier, constructor),
        constructor_arguments(arguments, module),
      )
  }
}

fn constructor_arguments(
  arguments: List(glance.Field(glance.Pattern)),
  module: Module,
) -> Arguments {
  let labelled =
    list.filter_map(arguments, fn(argument) {
      case argument {
        glance.LabelledField(label:, item:, ..) ->
          Ok(#(label, shape(item, module)))
        glance.ShorthandField(label:, ..) -> Ok(#(label, Anything))
        glance.UnlabelledField(..) -> Error(Nil)
      }
    })
  case labelled, list.length(labelled) == list.length(arguments) {
    [], _ ->
      Positional(list.map(visit.field_items(arguments), shape(_, module)))
    _, True -> Labelled(dict.from_list(labelled))
    _, False -> Mixed
  }
}

// Whether an overlap of `earlier` with `later`, two alternatives, might
// make `later` unreachable.
fn counts(earlier: List(Shape), later: List(Shape)) -> Bool {
  !any_disjoint(earlier, later)
  && covers_all(list.zip(earlier, later)) != CoversButLiterals
}

// Whether no value matches both patterns.
fn disjoint(a: Shape, b: Shape) -> Bool {
  case a, b {
    IntValue(a), IntValue(b) -> a != b
    FloatValue(a), FloatValue(b) -> a != b
    StringValue(a), StringValue(b) -> a != b
    StringValue(text), PrefixValue(prefix)
    | PrefixValue(prefix), StringValue(text)
    -> !string.starts_with(text, prefix)
    PrefixValue(a), PrefixValue(b) ->
      !string.starts_with(a, b) && !string.starts_with(b, a)
    Constructor(Ok(a), a_arguments), Constructor(Ok(b), b_arguments) ->
      a != b || arguments_disjoint(a_arguments, b_arguments)
    TupleOf(a), TupleOf(b) -> any_disjoint(a, b)
    ListOf(a, a_tail), ListOf(b, b_tail) -> {
      let a_length = list.length(a)
      let b_length = list.length(b)
      let lengths = case a_tail, b_tail {
        False, False -> a_length != b_length
        False, True -> a_length < b_length
        True, False -> b_length < a_length
        True, True -> False
      }
      lengths || any_disjoint(a, b)
    }
    _, _ -> False
  }
}

fn any_disjoint(a: List(Shape), b: List(Shape)) -> Bool {
  list.any(list.zip(a, b), fn(pair) { disjoint(pair.0, pair.1) })
}

fn arguments_disjoint(a: Arguments, b: Arguments) -> Bool {
  case a, b {
    Positional(a), Positional(b) -> any_disjoint(a, b)
    Labelled(a), Labelled(b) ->
      dict.to_list(a)
      |> list.any(fn(entry) {
        case dict.get(b, entry.0) {
          Ok(other) -> disjoint(entry.1, other)
          Error(Nil) -> False
        }
      })
    _, _ -> False
  }
}

// How far an earlier pattern matches every value a later one does.
type Coverage {
  Covers
  // At every position but some where the earlier pattern has a literal and
  // the later one matches any value.
  CoversButLiterals
  DoesNotCover
}

fn covers_all(pairs: List(#(Shape, Shape))) -> Coverage {
  list.fold_until(pairs, Covers, fn(coverage, pair) {
    case covers(pair.0, pair.1) {
      DoesNotCover -> list.Stop(DoesNotCover)
      CoversButLiterals -> list.Continue(CoversButLiterals)
      Covers -> list.Continue(coverage)
    }
  })
}

fn covers(earlier: Shape, later: Shape) -> Coverage {
  case earlier, later {
    Anything, _ -> Covers
    IntValue(_), Anything
    | FloatValue(_), Anything
    | StringValue(_), Anything
    | PrefixValue(_), Anything
    | OtherLiteral, Anything
    -> CoversButLiterals
    TupleOf(elements), Anything ->
      covers_all(list.map(elements, fn(element) { #(element, Anything) }))
    ListOf([], True), _ -> Covers
    IntValue(a), IntValue(b) if a == b -> Covers
    FloatValue(a), FloatValue(b) if a == b -> Covers
    StringValue(a), StringValue(b) if a == b -> Covers
    PrefixValue(prefix), StringValue(text)
    | PrefixValue(prefix), PrefixValue(text)
    ->
      case string.starts_with(text, prefix) {
        True -> Covers
        False -> DoesNotCover
      }
    Constructor(Ok(a), a_arguments), Constructor(Ok(b), b_arguments) if a == b ->
      arguments_cover(a_arguments, b_arguments)
    TupleOf(a), TupleOf(b) -> covers_all(list.zip(a, b))
    ListOf(a, a_tail), ListOf(b, b_tail) -> {
      let a_length = list.length(a)
      let b_length = list.length(b)
      let lengths = case a_tail, b_tail {
        False, False -> a_length == b_length
        False, True -> False
        True, _ -> a_length <= b_length
      }
      case lengths {
        True -> covers_all(list.zip(a, b))
        False -> DoesNotCover
      }
    }
    _, _ -> DoesNotCover
  }
}

// Whether a constructor's earlier arguments match every value its later
// ones do, a position or label the later pattern leaves out matching any
// value.
fn arguments_cover(earlier: Arguments, later: Arguments) -> Coverage {
  case earlier, later {
    // A position the later pattern leaves out matches any value.
    Positional(earlier), Positional(later) ->
      list.append(later, list.repeat(Anything, list.length(earlier)))
      |> list.zip(earlier, _)
      |> covers_all
    Labelled(earlier), Labelled(later) ->
      dict.to_list(earlier)
      |> list.map(fn(entry) {
        #(entry.1, dict.get(later, entry.0) |> result.unwrap(Anything))
      })
      |> covers_all
    Labelled(earlier), Positional([]) ->
      dict.values(earlier)
      |> list.map(fn(shape) { #(shape, Anything) })
      |> covers_all
    Positional([]), _ -> Covers
    _, _ -> DoesNotCover
  }
}
