//// Every form all-clauses-identical reports, one per function. These
//// functions never run, but for `negated`, `grouped`, `joined`, `captured`,
//// `used` and `piped`, which tests run beside their fixes: the module is
//// here to be linted, and compiled by every build with
//// `--warnings-as-errors`, which shows the compiler is silent on it.

import gleam/dict.{type Dict}
import gleam/io
import gleam/option.{None, Some}

pub type Role {
  Admin
  Guest
}

pub type User {
  User(name: String, role: Role)
}

const limit = 10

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

/// A constructor without fields, a constant that can't hold a function
/// and a reference to a function: none makes a function where it's read.
pub fn nothing(role: Role) -> option.Option(Int) {
  case role {
    Admin -> None
    Guest -> None
  }
}

pub fn limit_of(role: Role) -> Int {
  case role {
    Admin -> limit
    Guest -> limit
  }
}

pub fn loader(role: Role) -> fn(String) -> Result(String, Nil) {
  case role {
    Admin -> load
    Guest -> load
  }
}

/// An operand whose body is an operator, which the hint puts in a block,
/// as `2 * 1 + 2` would group otherwise.
pub fn grouped(flag: Bool) -> Int {
  2
  * case flag {
    True -> 1 + 2
    False -> 1 + 2
  }
}

/// A body that starts with `-` after a statement, which in place of the
/// `case` would be a subtraction from it.
pub fn joined(flag: Bool, value: fn() -> Int, n: Int) -> Int {
  value()
  case flag {
    True -> -n
    False -> -n
  }
}

/// An operator body as a capture's function, where `f |> identity(1, _)`
/// would capture `identity`.
pub fn captured(flag: Bool, f: fn(Int, Int) -> Int) -> fn(Int) -> Int {
  case flag {
    True -> f |> identity
    False -> f |> identity
  }(1, _)
}

/// A call body where Gleam gives the `case` an argument: as a `use`'s
/// function, where `make(7)` would get the callback, and on the right of
/// a pipe, where it would get the left.
pub fn used(flag: Bool) -> Int {
  use n <-
    case flag {
      True -> make(7)
      False -> make(7)
    }
  n + 1
}

pub fn piped(flag: Bool) -> Int {
  fn(n) { n + 1 }
  |> case flag {
    True -> make(7)
    False -> make(7)
  }
}

/// An operator body as a bit-array segment and after `panic as`, where it
/// wouldn't parse or would group otherwise.
pub fn packed(flag: Bool, n: Int) -> BitArray {
  <<
    case flag {
      True -> n + 1
      False -> n + 1
    },
  >>
}

pub fn failing(flag: Bool, name: String) -> Nil {
  panic as case flag {
      True -> "no " <> name
      False -> "no " <> name
    }
}

/// A parameter as the subject.
pub fn greeting(role: Role) -> String {
  case role {
    Admin -> "Welcome"
    Guest -> "Welcome"
  }
}

/// Alternatives, and a guard, which may differ.
pub fn size(n: Int, limit: Int) -> String {
  case n {
    0 | 1 -> "small"
    m if m > limit -> "small"
    _ -> "small"
  }
}

/// Two subjects.
pub fn both(ready: Bool, done: Bool) -> Int {
  case ready, done {
    True, _ -> 0
    False, True -> 0
    False, False -> 0
  }
}

/// A field access as the subject, its container read in the bodies.
pub fn title(user: User) -> String {
  case user.role {
    Admin -> user.name
    Guest -> user.name
  }
}

/// A variable a clause destructured from a parameter as the subject.
pub fn first_greeting(users: List(User)) -> String {
  case users {
    [User(role:, ..), ..] ->
      case role {
        Admin -> "Hello"
        Guest -> "Hello"
      }
    [] -> "Nobody"
  }
}

/// A call as the subject, which runs code, so the hint keeps it.
pub fn touch(path: String) -> Nil {
  case load(path) {
    Ok(_) -> Nil
    Error(_) -> Nil
  }
}

/// Text outside ASCII before the subject and in it.
pub fn touch_noted(name: String) -> Nil {
  io.println("café")
  case load("é/" <> name) {
    Ok(_) -> Nil
    Error(_) -> Nil
  }
}

/// Two subjects that run code, kept in order.
pub fn touch_both(first: String, second: String) -> Nil {
  case load(first), load(second) {
    Ok(_), _ -> Nil
    Error(_), _ -> Nil
  }
}

/// One subject of two that runs code.
pub fn touch_if(path: String, ready: Bool) -> Nil {
  case load(path), ready {
    Ok(_), _ -> Nil
    Error(_), _ -> Nil
  }
}

/// A subject with a backtick, which the hint names rather than writes.
pub fn touch_quoted() -> Nil {
  case load("a `quoted` path") {
    Ok(_) -> Nil
    Error(_) -> Nil
  }
}

/// A body over several lines, which the hint names rather than writes.
pub fn touch_logged(path: String) -> Nil {
  case load(path) {
    Ok(_) -> {
      io.println("done")
      Nil
    }
    Error(_) -> {
      io.println("done")
      Nil
    }
  }
}

/// A body that starts with `-`, which the edit writes in a block of its
/// own, so that it isn't read as a subtraction from the kept subject.
pub fn negated(path: String, n: Int) -> Int {
  case load(path) {
    Ok(_) -> -n
    Error(_) -> -n
  }
}

/// The callback of `dict.upsert`.
pub fn mark(seen: Dict(String, Bool), key: String) -> Dict(String, Bool) {
  dict.upsert(seen, key, fn(entry) {
    case entry {
      Some(_) -> True
      None -> True
    }
  })
}

/// Piped.
pub fn mark_piped(seen: Dict(String, Bool), key: String) -> Dict(String, Bool) {
  seen
  |> dict.upsert(key, fn(entry) {
    case entry {
      Some(_) -> True
      None -> True
    }
  })
}

/// With labels, out of order.
pub fn mark_labelled(
  seen: Dict(String, Bool),
  key: String,
) -> Dict(String, Bool) {
  dict.upsert(
    with: fn(entry) {
      case entry {
        Some(_) -> True
        None -> True
      }
    },
    in: seen,
    update: key,
  )
}
