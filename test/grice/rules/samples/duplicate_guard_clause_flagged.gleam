//// Every form duplicate-guard-clause reports, one per function. These
//// functions never run: the module is here to be linted, and compiled by
//// every build with `--warnings-as-errors`, which shows the compiler is
//// silent on it.

import gleam/int

pub type Reading {
  Valid(Int)
  Missing
}

pub type Sensor {
  Sensor(reading: Reading, limit: Int)
}

pub type Point {
  Point(x: Int, y: Int)
}

/// The repeat names its binding otherwise, and its guard reads an outer
/// variable, `limit`. `Missing` matches other values, so the repeat is
/// reachable, and never runs.
pub fn describe(reading: Reading, limit: Int) -> String {
  case reading {
    Valid(value) if value > limit -> "high"
    Missing -> "missing"
    Valid(level) if level > limit -> "too high"
    Valid(_) -> "normal"
  }
}

/// Alternatives, each of the repeat's with an equal one, in another order.
pub fn either(pair: #(Int, Int), limit: Int) -> String {
  case pair {
    #(x, 0) | #(0, x) if x > limit -> "one side"
    #(0, y) | #(y, 0) if y > limit -> "one side again"
    _ -> "neither"
  }
}

/// Alternatives an earlier clause has with another, after two clauses that
/// have them apart: both repeats are of the third clause.
pub fn apart(n: Int, keep: Bool) -> Int {
  case n {
    0 if keep -> 1
    1 if keep -> 2
    0 | 1 | 2 if keep -> 3
    0 | 1 if keep -> 4
    1 | 0 if keep -> 5
    _ -> 6
  }
}

/// Two subjects, past an unguarded clause with another Int.
pub fn both(left: Int, right: Int) -> String {
  case left, right {
    0, n if n > 10 -> "large"
    1, _ -> "one"
    0, m if m > 10 -> "large again"
    _, _ -> "other"
  }
}

/// A call as the subject.
pub fn parsed(text: String) -> String {
  case int.parse(text) {
    Ok(n) if n > 0 -> "positive"
    Ok(m) if m > 0 -> "positive again"
    _ -> "other"
  }
}

/// A field access as the subject, and in the guards.
pub fn check(sensor: Sensor) -> String {
  case sensor.reading {
    Valid(value) if value > sensor.limit -> "high"
    Valid(level) if level > sensor.limit -> "high again"
    _ -> "fine"
  }
}

/// A variable a clause destructured from a parameter as the subject.
pub fn first(readings: List(Reading), limit: Int) -> String {
  case readings {
    [first, ..] ->
      case first {
        Valid(value) if value > limit -> "high"
        Valid(level) if level > limit -> "high again"
        _ -> "fine"
      }
    [] -> "none"
  }
}

/// A shorthand label binds the variable a labelled field names otherwise.
pub fn side(point: Point) -> String {
  case point {
    Point(x:, ..) if x > 0 -> "right"
    Point(x: across, ..) if across > 0 -> "right again"
    _ -> "left"
  }
}

/// String prefixes, past a string the prefix doesn't start.
pub fn command(line: String, verbose: Bool) -> String {
  case line {
    "run " <> task if verbose -> task
    "stop" -> "stopped"
    "run " <> job if verbose -> job
    _ -> line
  }
}

/// Strings compare as written, escapes included, as the compiler compares
/// them: no earlier clause has the text of the repeat.
pub fn multi_line(input: List(String), text: String) -> String {
  case input {
    ["\"", "\"", "\"", ..] -> "end"
    ["\\", "\n", ..] -> "joined"
    ["\r\n", ..] if text == "" -> "skipped"
    ["\n", ..] if text == "" -> "skipped"
    ["\r\n", ..] if text == "" -> "skipped again"
    _ -> text
  }
}

/// `"\u{61}"` is the string `"a"` is, but the compiler compares them as
/// written and is silent. The repeat never runs either way.
pub fn escaped(text: String, verbose: Bool) -> Int {
  case text {
    "a" -> 1
    "\u{61}" if verbose -> 2
    "\u{61}" if verbose -> 3
    _ -> 4
  }
}
