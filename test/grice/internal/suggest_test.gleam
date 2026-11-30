//// Tests for the edit distance and the closest known name: the distance
//// itself, the threshold at several lengths, ties, graphemes, and no
//// suggestion. The hints are tested at each site that gives one.

import grice/internal/suggest

// Distance

pub fn distance_counts_insertions_deletions_and_substitutions_test() {
  assert suggest.distance(between: "include", and: "include") == 0
  assert suggest.distance(between: "include", and: "includes") == 1
  assert suggest.distance(between: "includes", and: "include") == 1
  assert suggest.distance(between: "include", and: "inclode") == 1
  // A transposition is two substitutions.
  assert suggest.distance(between: "rules", and: "rlues") == 2
  assert suggest.distance(between: "", and: "rules") == 5
  assert suggest.distance(between: "rules", and: "") == 5
  assert suggest.distance(between: "", and: "") == 0
}

// Two graphemes and three code points, so one substitution in graphemes
// and two edits in code points. Then five graphemes and six code points,
// so a limit of one in graphemes and two in code points, for a distance of
// two.
pub fn distance_counts_graphemes_test() {
  assert suggest.distance(between: "x\u{1F1FA}\u{1F1F3}", and: "xy") == 1
  assert suggest.closest(to: "x\u{1F1FA}\u{1F1F3}", among: ["xy"]) == Ok("xy")
  assert suggest.closest(to: "abcx\u{1F1FA}\u{1F1F3}", among: ["abcyz"])
    == Error(Nil)
}

// Threshold

// The limit is a third of the unknown name's length, and at least one.
pub fn closest_allows_a_third_of_the_length_test() {
  assert suggest.closest(to: "ab", among: ["ax"]) == Ok("ax")
  assert suggest.closest(to: "ab", among: ["xy"]) == Error(Nil)
  assert suggest.closest(to: "abc", among: ["abx"]) == Ok("abx")
  assert suggest.closest(to: "abc", among: ["axx"]) == Error(Nil)
  assert suggest.closest(to: "abcdef", among: ["abcdxx"]) == Ok("abcdxx")
  assert suggest.closest(to: "abcdef", among: ["abcxxx"]) == Error(Nil)
  assert suggest.closest(to: "abcdefghi", among: ["abcdefxxx"])
    == Ok("abcdefxxx")
  assert suggest.closest(to: "abcdefghi", among: ["abcdexxxx"]) == Error(Nil)
}

// Choosing

pub fn closest_takes_the_nearest_name_test() {
  assert suggest.closest(to: "inclde", among: ["exclude", "include"])
    == Ok("include")
}

pub fn closest_breaks_a_tie_alphabetically_test() {
  assert suggest.closest(to: "abc", among: ["abd", "abb"]) == Ok("abb")
}

pub fn closest_finds_nothing_among_no_names_test() {
  assert suggest.closest(to: "include", among: []) == Error(Nil)
}
