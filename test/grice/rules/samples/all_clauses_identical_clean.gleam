//// `case` expressions all-clauses-identical leaves alone, and the edits
//// its hints suggest. These functions never run, but for those tests run
//// beside the forms they fix or would change: `negated`, `grouped`,
//// `joined`, `captured`, `used`, `piped`, `maker` and `one_maker`.

import gleam/dict.{type Dict}
import gleam/option.{type Option, None, Some}

pub type Role {
  Admin
  Guest
}

pub type Measure {
  Length(unit: String, value: Int)
  Weight(value: Int, unit: String)
}

pub type Item {
  Item(Int)
}

pub type Holder {
  Holder(make: fn(Int) -> Item)
}

const default_role = Admin

const constructor = Item

const holder = Holder(Item)

fn identity(value: a) -> a {
  value
}

fn make(n: Int) -> fn(fn(Int) -> Int) -> Int {
  fn(next) { next(n) }
}

fn load(path: String) -> Result(String, Nil) {
  case path {
    "" -> Error(Nil)
    _ -> Ok(path)
  }
}

fn with_role(role: Role, next: fn(Role) -> String) -> String {
  next(role)
}

/// The fix: the body alone, its parameter annotated, since the patterns
/// were all that fixed its type.
pub fn greeting(_role: Role) -> String {
  "Welcome"
}

/// The fix for a subject that runs code: kept with `let _`.
pub fn touch(path: String) -> Nil {
  let _ = load(path)
  Nil
}

/// The fix for a body that starts with `-`: the hint's edit,
/// `{ let _ = load(path) { -n } }`, as the formatter writes it.
pub fn negated(path: String, n: Int) -> Int {
  let _ = load(path)
  { -n }
}

/// The fixes for a body that is an operator or starts with `-`: the
/// hint's edit, the body in a block, which groups as the `case` did
/// wherever it is.
pub fn grouped(_flag: Bool) -> Int {
  2 * { 1 + 2 }
}

pub fn joined(_flag: Bool, value: fn() -> Int, n: Int) -> Int {
  value()
  { -n }
}

pub fn captured(_flag: Bool, f: fn(Int, Int) -> Int) -> fn(Int) -> Int {
  { f |> identity }(1, _)
}

/// The fixes for a call body where Gleam gives the `case` an argument:
/// the body in a block, which gets that argument as the `case` did.
pub fn used(_flag: Bool) -> Int {
  use n <- { make(7) }
  n + 1
}

pub fn piped(_flag: Bool) -> Int {
  fn(n) { n + 1 } |> { make(7) }
}

pub fn packed(_flag: Bool, n: Int) -> BitArray {
  <<{ n + 1 }>>
}

pub fn failing(_flag: Bool, name: String) -> Nil {
  panic as { "no " <> name }
}

/// The fix for the callback of `dict.upsert`, with the dict annotated, as
/// the callback's patterns may have been all that fixed its value type.
pub fn mark(seen: Dict(String, Bool), key: String) -> Dict(String, Bool) {
  dict.insert(seen, key, True)
}

/// Guards that run code. On JavaScript, joining strings raises past V8's
/// length limit, and a bit array on an Int it can't encode, so the guard
/// can decide whether the `case` gives its value.
pub fn doubled(s: String, text: String) -> Int {
  case s {
    "" if text <> text == "" -> 1
    _ -> 1
  }
}

pub fn encoded(n: Int, number: Int) -> Int {
  case n {
    0 if <<number:size(64)>> == <<>> -> 1
    _ -> 1
  }
}

/// Bodies that differ.
pub fn label(role: Role) -> String {
  case role {
    Admin -> "admin"
    Guest -> "guest"
  }
}

/// Bodies that use what their clause binds.
pub fn either(result: Result(String, String)) -> String {
  case result {
    Ok(text) -> text
    Error(text) -> text
  }
}

/// `panic as` bodies, which say where they are.
pub fn never(role: Role) -> String {
  case role {
    Admin -> panic as "unreachable"
    Guest -> panic as "unreachable"
  }
}

/// Bodies that make a function, which differ on Erlang by where they're
/// made.
pub fn handler(role: Role) -> fn() -> Int {
  case role {
    Admin -> fn() { 1 }
    Guest -> fn() { 1 }
  }
}

/// Bodies that name a constructor with a field as a value, and constants
/// that hold one, alone or in a field: the compiler makes a function where
/// each is read, so on Erlang the two clauses make two that differ.
pub fn maker(role: Role) -> fn(Int) -> Item {
  case role {
    Admin -> Item
    Guest -> Item
  }
}

pub fn constant_maker(role: Role) -> fn(Int) -> Item {
  case role {
    Admin -> constructor
    Guest -> constructor
  }
}

pub fn held(role: Role) -> Holder {
  case role {
    Admin -> holder
    Guest -> holder
  }
}

/// What replacing `maker`'s `case` with its body would give: a function
/// made at one place, the same each time on Erlang.
pub fn one_maker(_role: Role) -> fn(Int) -> Item {
  Item
}

/// Bodies with `use`, whose callback is a function.
pub fn named(role: Role) -> String {
  case role {
    Admin -> {
      use other <- with_role(Guest)
      label(other)
    }
    Guest -> {
      use other <- with_role(Guest)
      label(other)
    }
  }
}

/// A bit-array pattern.
pub fn bits(data: BitArray) -> Int {
  case data {
    <<_>> -> 1
    _ -> 1
  }
}

/// Each clause narrows `measure`, so `measure.value` reads a field at
/// another position in each, and wouldn't compile outside the `case`.
pub fn amount(measure: Measure) -> Int {
  case measure {
    Length(..) -> measure.value
    Weight(..) -> measure.value
  }
}

/// A module constant as the subject, whose value the rule doesn't follow.
pub fn default_greeting() -> String {
  case default_role {
    Admin -> "Welcome"
    Guest -> "Welcome"
  }
}

/// `True` may cover what `_` matches for all the rule can tell, so it's
/// left alone, though the compiler is silent.
pub fn flagged(ready: Bool) -> Int {
  case ready {
    True -> 1
    _ -> 1
  }
}

/// An upsert callback whose body uses its parameter.
pub fn count(counts: Dict(String, Int), key: String) -> Dict(String, Int) {
  dict.upsert(counts, key, fn(entry: Option(Int)) {
    case entry {
      Some(n) -> n + 1
      None -> 1
    }
  })
}
