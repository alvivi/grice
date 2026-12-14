//// Clauses duplicate-guard-clause leaves alone, and the edits its hints
//// suggest. These functions never run.

pub type Reading {
  Valid(Int)
  Missing
}

const threshold = 10

/// The fix: the repeat removed.
pub fn describe(reading: Reading, limit: Int) -> String {
  case reading {
    Valid(value) if value > limit -> "high"
    Missing -> "missing"
    Valid(_) -> "normal"
  }
}

/// Another guard.
pub fn wider(reading: Reading, limit: Int) -> String {
  case reading {
    Valid(value) if value > limit -> "high"
    Valid(level) if level >= limit -> "at the limit"
    _ -> "normal"
  }
}

/// Other patterns, with the same guard.
pub fn signs(left: Int, right: Int, flag: Bool) -> String {
  case left, right {
    0, _ if flag -> "left zero"
    _, 0 if flag -> "right zero"
    _, _ -> "neither"
  }
}

/// A later clause without a guard runs when the guard fails.
pub fn unguarded(n: Int, limit: Int) -> Int {
  case n {
    m if m > limit -> limit
    m -> m
  }
}

/// A bit-array pattern.
pub fn bits(data: BitArray) -> Int {
  case data {
    <<first>> if first > 0 -> 1
    <<second>> if second > 0 -> 2
    _ -> 3
  }
}

/// A module constant as the subject, whose value the rule doesn't follow.
pub fn constant(limit: Int) -> Int {
  case threshold {
    n if n > limit -> 1
    m if m > limit -> 2
    _ -> 3
  }
}

/// The unguarded `True` may cover the repeat for all the rule can tell, so
/// it's left alone, though the compiler is silent.
pub fn past_a_constructor(flag: Bool, other: Bool) -> Int {
  case flag {
    True -> 1
    x if x == other -> 2
    y if y == other -> 3
    _ -> 4
  }
}

/// The fix for a repeat whose body was all that fixed `bonus`'s type, so
/// it's annotated.
pub fn scored(points: Int, limit: Int, _bonus: Int) -> Int {
  case points {
    p if p > limit -> limit
    _ -> 0
  }
}
