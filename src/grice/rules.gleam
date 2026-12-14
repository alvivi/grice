//// The rules grice ships. For the API that writes rules, see `grice/rule`.
////
//// `default` is the default set, which `gleam run -m grice` runs. Each
//// built-in rule is also a function of its own, so a project with an entry
//// module of its own, such as `dev/lint.gleam`, can run the default set
//// beside its own rules:
////
//// ```gleam
//// import grice
//// import grice/rules
//// import my_app/lint/no_io_in_view
////
//// pub fn main() -> Nil {
////   grice.run([no_io_in_view.rule(), ..rules.default()])
//// }
//// ```
////
//// Every built-in rule reports warnings. To make one an error, list the
//// rules by name and change its severity:
////
//// ```gleam
//// import grice
//// import grice/diagnostic
//// import grice/rule
//// import grice/rules
////
//// pub fn main() -> Nil {
////   grice.run([rules.no_echo() |> rule.with_severity(diagnostic.Error)])
//// }
//// ```
////
//// A rule left out of that list doesn't run. To turn a rule off for some
//// paths only, ignore its code in `gleam.toml` instead. Built-in codes
//// start with `grice_rules/`, and are ignored and suppressed like any
//// rule's. [Built-in rules](https://github.com/alvivi/grice/blob/main/docs/RULES.md)
//// describes each rule.
////
//// `simplify` is an opt-in pack, which `gleam run -m grice` doesn't run:
//// rules for code that is correct but takes the long way round, where
//// shorter code does the same on the target grice lints for: one standard
//// library function, or less code, such as a clause that never runs or a
//// `case` whose clauses do the same (see `fold_plus` and
//// `constant_result_operation` for code also built for JavaScript). No rule
//// is in more than one set, so a project adds the pack to the default set
//// in an entry module of its own:
////
//// ```gleam
//// import gleam/list
//// import grice
//// import grice/rules
////
//// pub fn main() -> Nil {
////   grice.run(list.append(rules.default(), rules.simplify()))
//// }
//// ```
////
//// `library` is the library pack, another opt-in set: rules for a package
//// published to Hex, about what it offers its users. Its rules report only
//// on the modules under `src/`, which is what a package publishes, though
//// `needlessly_public_function` reads every module of the project for the
//// uses it looks for. A package runs it beside the default set the same
//// way:
////
//// ```gleam
//// import gleam/list
//// import grice
//// import grice/rules
////
//// pub fn main() -> Nil {
////   grice.run(list.append(rules.default(), rules.library()))
//// }
//// ```
////
//// `preview` is the preview pack, a third opt-in set: rules that find bugs
//// and wait there for the evidence the default set asks for. Its rules may
//// change what they flag, move or go in any release, as
//// [How the sets change](https://github.com/alvivi/grice/blob/main/docs/RULES.md#how-the-sets-change)
//// says. A project runs it beside the default set the same way:
////
//// ```gleam
//// import gleam/list
//// import grice
//// import grice/rules
////
//// pub fn main() -> Nil {
////   grice.run(list.append(rules.default(), rules.preview()))
//// }
//// ```

import gleam/list
import gleam/string
import grice/internal/rules/all_clauses_identical
import grice/internal/rules/check_then_assert
import grice/internal/rules/constant_length_comparison
import grice/internal/rules/constant_result_operation
import grice/internal/rules/duplicate_guard_clause
import grice/internal/rules/filter_then_length
import grice/internal/rules/fold_plus
import grice/internal/rules/ineffective_double_comparison
import grice/internal/rules/internal_type_in_public_api
import grice/internal/rules/list_map_then_flatten
import grice/internal/rules/map_then_flatten
import grice/internal/rules/needlessly_public_function
import grice/internal/rules/no_echo
import grice/internal/rules/no_length_for_emptiness
import grice/internal/rules/random_always_zero
import grice/internal/rules/reverse_then_first
import grice/internal/rules/self_assigned_field
import grice/rule.{type Rule}

/// The default set, which `gleam run -m grice` runs: every rule below, in
/// the order they're listed.
pub fn default() -> List(Rule) {
  in_set(DefaultSet)
}

/// `grice_rules/no-echo`: an `echo` left in a module outside `test/` and
/// `dev/`. `gleam build` accepts it, but `gleam publish` refuses a package
/// that has one, and an application prints it whenever the code runs.
///
/// Flagged:
///
/// ```gleam
/// pub fn total(prices: List(Int)) -> Int {
///   prices |> echo |> int.sum
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn total(prices: List(Int)) -> Int {
///   prices |> int.sum
/// }
/// ```
///
/// [no-echo](https://github.com/alvivi/grice/blob/main/docs/RULES.md#no-echo)
/// in the rule reference.
pub fn no_echo() -> Rule {
  documented(no_echo.rule())
}

/// `grice_rules/ineffective-double-comparison`: in a chain of `&&` or of
/// `||`, a comparison of a variable or a field access with an Int literal
/// that the comparisons before it already decide. It's always true where
/// it runs, never true there, or the whole `&&` chain can never be true.
/// It's most often a range written the wrong way round.
///
/// Flagged, since `48 >= char` is `char <= 48`, which makes `char <= 57`
/// always true:
///
/// ```gleam
/// pub fn is_digit(char: Int) -> Bool {
///   48 >= char && char <= 57
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn is_digit(char: Int) -> Bool {
///   48 <= char && char <= 57
/// }
/// ```
///
/// [ineffective-double-comparison](https://github.com/alvivi/grice/blob/main/docs/RULES.md#ineffective-double-comparison)
/// in the rule reference.
pub fn ineffective_double_comparison() -> Rule {
  documented(ineffective_double_comparison.rule())
}

/// `grice_rules/no-length-for-emptiness`: `string.length` or `list.length`
/// compared with 0 or 1, or matched on 0 in a `case`, to check whether a
/// string or a list is empty. Both walk the whole value to count it, and
/// `string.length`'s docs say to avoid it in a loop. It finds the
/// functions by what girard resolved, however they're imported or piped,
/// and leaves alone the `list.length` forms the compiler already warns on.
///
/// Flagged:
///
/// ```gleam
/// pub fn greeting(name: String) -> String {
///   case string.length(name) > 0 {
///     True -> "Hello, " <> name
///     False -> "Hello"
///   }
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn greeting(name: String) -> String {
///   case name != "" {
///     True -> "Hello, " <> name
///     False -> "Hello"
///   }
/// }
/// ```
///
/// [no-length-for-emptiness](https://github.com/alvivi/grice/blob/main/docs/RULES.md#no-length-for-emptiness)
/// in the rule reference.
pub fn no_length_for_emptiness() -> Rule {
  documented(no_length_for_emptiness.rule())
}

/// `grice_rules/check-then-assert`: a `Result` or an `Option` tested with
/// `result.is_ok`, `result.is_error`, `option.is_some` or
/// `option.is_none`, and then `let assert`-ed on a path where the test
/// already proved the asserted variant. Gleam's conventions page calls
/// checking then asserting an anti-pattern that "should never be done".
/// It follows `case` clauses, `bool.guard` and `bool.lazy_guard`, and
/// stays silent wherever the compiler already knows the variant.
///
/// Flagged:
///
/// ```gleam
/// pub fn port(text: String) -> Int {
///   let parsed = int.parse(text)
///   use <- bool.guard(when: result.is_error(parsed), return: 80)
///   let assert Ok(port) = parsed
///   port
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn port(text: String) -> Int {
///   case int.parse(text) {
///     Ok(port) -> port
///     Error(Nil) -> 80
///   }
/// }
/// ```
///
/// [check-then-assert](https://github.com/alvivi/grice/blob/main/docs/RULES.md#check-then-assert)
/// in the rule reference.
pub fn check_then_assert() -> Rule {
  documented(check_then_assert.rule())
}

/// The simplify pack, an opt-in set that `gleam run -m grice` doesn't run:
/// every rule below this one, in the order they're listed. Each flags code
/// that is correct but takes the long way round, where shorter code does
/// the same: one standard library function, or less code, such as a clause
/// that never runs, a `case` whose clauses do the same, an operation whose
/// result its constant operand decides, or a field set to the value it
/// has. Each rewrite it suggests gives the same result on the
/// target grice lints for, calls any function passed to it the same way,
/// and keeps any code it would drop that runs; where code it drops was all
/// that fixed a type, its hint says to annotate it. `fold_plus` and
/// `constant_result_operation` say what code also built for JavaScript can
/// see.
pub fn simplify() -> List(Rule) {
  in_set(SimplifyPack)
}

/// `grice_rules/map-then-flatten`: `result.map` then `result.flatten`, or
/// `option.map` then `option.flatten`, nested or piped. `result.try` and
/// `option.then` do both in one call, and their docs say they're "the
/// equivalent of calling `map` followed by `flatten`".
///
/// Flagged:
///
/// ```gleam
/// pub fn port(text: String) -> Result(Int, Nil) {
///   text |> int.parse |> result.map(valid_port) |> result.flatten
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn port(text: String) -> Result(Int, Nil) {
///   text |> int.parse |> result.try(valid_port)
/// }
/// ```
///
/// [map-then-flatten](https://github.com/alvivi/grice/blob/main/docs/RULES.md#map-then-flatten)
/// in the rule reference.
pub fn map_then_flatten() -> Rule {
  documented(map_then_flatten.rule())
}

/// `grice_rules/list-map-then-flatten`: `list.map` then `list.flatten`,
/// nested or piped. `list.flat_map` does both in one call: its docs say it
/// "Maps the list with the given function into a list of lists, and then
/// flattens it."
///
/// Flagged:
///
/// ```gleam
/// pub fn words(lines: List(String)) -> List(String) {
///   lines |> list.map(string.split(_, " ")) |> list.flatten
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn words(lines: List(String)) -> List(String) {
///   lines |> list.flat_map(string.split(_, " "))
/// }
/// ```
///
/// [list-map-then-flatten](https://github.com/alvivi/grice/blob/main/docs/RULES.md#list-map-then-flatten)
/// in the rule reference.
pub fn list_map_then_flatten() -> Rule {
  documented(list_map_then_flatten.rule())
}

/// `grice_rules/filter-then-length`: `list.filter` then `list.length`,
/// nested or piped. `list.filter` builds a new list only for `list.length`
/// to walk it, and `list.count` counts the elements that pass without
/// building one. It's silent where the count is checked for emptiness,
/// which `list.count` would still count in full.
///
/// Flagged:
///
/// ```gleam
/// pub fn adults(ages: List(Int)) -> Int {
///   ages |> list.filter(fn(age) { age >= 18 }) |> list.length
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn adults(ages: List(Int)) -> Int {
///   ages |> list.count(fn(age) { age >= 18 })
/// }
/// ```
///
/// [filter-then-length](https://github.com/alvivi/grice/blob/main/docs/RULES.md#filter-then-length)
/// in the rule reference.
pub fn filter_then_length() -> Rule {
  documented(filter_then_length.rule())
}

/// `grice_rules/reverse-then-first`: `list.reverse` then `list.first`,
/// nested or piped. `list.reverse` builds a reversed copy of the list only
/// for `list.first` to take one element of it, and `list.last` walks to
/// the last element without the copy.
///
/// Flagged:
///
/// ```gleam
/// pub fn latest(events: List(String)) -> Result(String, Nil) {
///   events |> list.reverse |> list.first
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn latest(events: List(String)) -> Result(String, Nil) {
///   events |> list.last
/// }
/// ```
///
/// [reverse-then-first](https://github.com/alvivi/grice/blob/main/docs/RULES.md#reverse-then-first)
/// in the rule reference.
pub fn reverse_then_first() -> Rule {
  documented(reverse_then_first.rule())
}

/// `grice_rules/fold-plus`: a `list.fold` that sums a list of ints from 0,
/// with `int.add` or an anonymous function that adds its two parameters.
/// `int.sum` adds up the same numbers: "Sums a list of ints."
///
/// On JavaScript, where an Int is a number, `int.sum` adds each element as
/// `element + total`, and adding in the other order can give a NaN result
/// other bits. So on a project whose target is JavaScript, the rule reads
/// only `fn(total, x) { x + total }`. Code built for JavaScript from a
/// project configured for Erlang, such as a library a JavaScript project
/// uses, gets every finding, and can see that difference.
///
/// Flagged, on a project whose target is Erlang:
///
/// ```gleam
/// pub fn total(prices: List(Int)) -> Int {
///   list.fold(prices, 0, int.add)
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn total(prices: List(Int)) -> Int {
///   int.sum(prices)
/// }
/// ```
///
/// [fold-plus](https://github.com/alvivi/grice/blob/main/docs/RULES.md#fold-plus)
/// in the rule reference.
pub fn fold_plus() -> Rule {
  documented(fold_plus.rule())
}

/// `grice_rules/duplicate-guard-clause`: a clause with a guard that
/// repeats an earlier clause of its `case`, the same patterns and the same
/// guard, whatever its variables are named. The earlier clause matches
/// every value it would first, and a guard has no effects, so it gives the
/// same answer on the same values and the later clause never runs. It's
/// silent wherever the compiler may already report the clause.
///
/// Flagged, where the third clause repeats the first:
///
/// ```gleam
/// pub fn describe(reading: Reading, limit: Int) -> String {
///   case reading {
///     Valid(value) if value > limit -> "high"
///     Missing -> "missing"
///     Valid(level) if level > limit -> "too high"
///     Valid(_) -> "normal"
///   }
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn describe(reading: Reading, limit: Int) -> String {
///   case reading {
///     Valid(value) if value > limit -> "high"
///     Missing -> "missing"
///     Valid(_) -> "normal"
///   }
/// }
/// ```
///
/// [duplicate-guard-clause](https://github.com/alvivi/grice/blob/main/docs/RULES.md#duplicate-guard-clause)
/// in the rule reference.
pub fn duplicate_guard_clause() -> Rule {
  documented(duplicate_guard_clause.rule())
}

/// `grice_rules/all-clauses-identical`: a `case` of two or more clauses
/// that all give the same value, so the `case` gives it whichever clause
/// matches. The value says the same in less code: the hint replaces the
/// `case` with it, and keeps a subject that runs code exactly once, as in
/// `{ let _ = load(path) Nil }`. On the callback of `dict.upsert`,
/// `dict.insert` sets the value in one call. It's silent wherever the
/// compiler may already report the `case` or one of its clauses.
///
/// Flagged:
///
/// ```gleam
/// pub fn mark(seen: Dict(String, Bool), key: String) -> Dict(String, Bool) {
///   dict.upsert(seen, key, fn(entry) {
///     case entry {
///       Some(_) -> True
///       None -> True
///     }
///   })
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn mark(seen: Dict(String, Bool), key: String) -> Dict(String, Bool) {
///   dict.insert(seen, key, True)
/// }
/// ```
///
/// [all-clauses-identical](https://github.com/alvivi/grice/blob/main/docs/RULES.md#all-clauses-identical)
/// in the rule reference.
pub fn all_clauses_identical() -> Rule {
  documented(all_clauses_identical.rule())
}

/// `grice_rules/constant-result-operation`: an operation whose result its
/// constant operand decides: `e && False` and `False && e`, always False;
/// `e || True` and `True || e`, always True; `!True` and `!False`; and on a
/// project whose target is Erlang, `e * 0` and `0 * e`, always 0. The value
/// says the same in less code: the hint writes it where the other operand
/// is plain or never runs, and keeps an operand that runs code exactly
/// once, as in `{ let _ = check(x) False }`. Clause guards are left alone.
///
/// On JavaScript an Int past about 1.8e308 is Infinity, and Infinity times
/// 0 is NaN, so the rule reads the products only on a project whose target
/// is Erlang. Code built for JavaScript from such a project gets every
/// finding, and can see that difference.
///
/// Flagged:
///
/// ```gleam
/// pub fn is_enabled(flags: Flags) -> Bool {
///   False && flags.beta
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn is_enabled(_flags: Flags) -> Bool {
///   False
/// }
/// ```
///
/// [constant-result-operation](https://github.com/alvivi/grice/blob/main/docs/RULES.md#constant-result-operation)
/// in the rule reference.
pub fn constant_result_operation() -> Rule {
  documented(constant_result_operation.rule())
}

/// `grice_rules/self-assigned-field`: a field of a record update set to
/// the value it already has, as in `Cursor(..cursor, column: cursor.column)`,
/// where `..cursor` copies `column` already. It reads updates of the
/// module's own constructors that give fewer fields than the constructor
/// has.
///
/// Flagged, where `Cursor` has more fields than `line` and `column`:
///
/// ```gleam
/// pub fn next_line(cursor: Cursor) -> Cursor {
///   Cursor(..cursor, line: cursor.line + 1, column: cursor.column)
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn next_line(cursor: Cursor) -> Cursor {
///   Cursor(..cursor, line: cursor.line + 1)
/// }
/// ```
///
/// [self-assigned-field](https://github.com/alvivi/grice/blob/main/docs/RULES.md#self-assigned-field)
/// in the rule reference.
pub fn self_assigned_field() -> Rule {
  documented(self_assigned_field.rule())
}

/// The library pack, an opt-in set that `gleam run -m grice` doesn't run:
/// every rule below this one, in the order they're listed. Each is about
/// what a package published to Hex offers its users, and reports only on
/// the modules under `src/`, even when `include` selects `test/` or `dev/`.
pub fn library() -> List(Rule) {
  in_set(LibraryPack)
}

/// `grice_rules/internal-type-in-public-api`: a public function, constant
/// or constructor whose signature, as written, names an internal type of
/// the package: a public custom type of an internal module or marked
/// `@internal`, or a type alias that isn't public API (private, marked
/// `@internal` or in an internal module) whose definition names an internal
/// type. The type is then part of the package's public API, though the
/// documentation generated for the package has no entry for it. A type
/// named through a public alias is fine, whatever the alias stands for, and
/// an unannotated declaration isn't read. It reads only modules under `src/`
/// that aren't internal, and knows a package's internal modules from
/// `name` and `internal_modules` in its `gleam.toml`. The compiler planned
/// this warning in gleam-lang/gleam#2234, and the rule retires once the
/// compiler ships it.
///
/// Flagged, where `listener` is the internal module
/// `my_server/internal/listener`:
///
/// ```gleam
/// pub fn start(name: process.Name(listener.Message)) -> Server {
///   todo
/// }
/// ```
///
/// Fixed, with `pub type ListenerMessage = listener.Message` in a module
/// that isn't internal:
///
/// ```gleam
/// pub fn start(name: process.Name(ListenerMessage)) -> Server {
///   todo
/// }
/// ```
///
/// [internal-type-in-public-api](https://github.com/alvivi/grice/blob/main/docs/RULES.md#internal-type-in-public-api)
/// in the rule reference.
pub fn internal_type_in_public_api() -> Rule {
  documented(internal_type_in_public_api.rule())
}

/// `grice_rules/needlessly-public-function`: a public function that isn't
/// part of the package's public API, since its module is internal or it's
/// marked `@internal`, which no other Gleam module of the project refers to,
/// tests included. It reads the whole project.
///
/// Flagged, where `my_app/internal/parser` is an internal module whose
/// `parse_line` no other module refers to:
///
/// ```gleam
/// pub fn parse_line(line: String) -> Result(Entry, Nil) {
///   todo
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// fn parse_line(line: String) -> Result(Entry, Nil) {
///   todo
/// }
/// ```
///
/// [needlessly-public-function](https://github.com/alvivi/grice/blob/main/docs/RULES.md#needlessly-public-function)
/// in the rule reference.
pub fn needlessly_public_function() -> Rule {
  documented(needlessly_public_function.rule())
}

/// The preview pack, an opt-in set that `gleam run -m grice` doesn't run:
/// every rule below this one, in the order they're listed. Each finds bugs
/// that real code has, and waits here for the evidence the default set
/// asks for. Its rules may change what they flag, move to another set or
/// go in any release, as
/// [How the sets change](https://github.com/alvivi/grice/blob/main/docs/RULES.md#how-the-sets-change)
/// says.
pub fn preview() -> List(Rule) {
  in_set(PreviewPack)
}

/// `grice_rules/constant-length-comparison`: a length compared with a
/// negative number, or with 0 by `>=` or `<`, whose result is the same
/// whatever the length: `list.length(xs) >= 0` is always True. A length is
/// never negative, so asserting such a comparison checks nothing, and a
/// condition on it always takes the same branch. It reads `list.length`,
/// `list.count`, `string.length`, `string.byte_size`,
/// `bit_array.byte_size`, `dict.size` and `set.size`, by what girard
/// resolved the call to.
///
/// Flagged:
///
/// ```gleam
/// pub fn split_test() {
///   let parts = string.split("a,b,c", ",")
///   assert list.length(parts) >= 0
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn split_test() {
///   let parts = string.split("a,b,c", ",")
///   assert list.length(parts) == 3
/// }
/// ```
///
/// [constant-length-comparison](https://github.com/alvivi/grice/blob/main/docs/RULES.md#constant-length-comparison)
/// in the rule reference.
pub fn constant_length_comparison() -> Rule {
  documented(constant_length_comparison.rule())
}

/// `grice_rules/random-always-zero`: `int.random(1)`, `int.random(0)` or
/// `float.truncate(float.random())`, a random number that is always 0.
/// `int.random`'s upper bound is exclusive, as its docs say, and
/// `float.random()` returns a Float below 1.0. It finds the functions by
/// what girard resolved the calls to, nested or piped.
///
/// Flagged:
///
/// ```gleam
/// pub fn coin() -> Bool {
///   int.random(1) == 0
/// }
/// ```
///
/// Fixed:
///
/// ```gleam
/// pub fn coin() -> Bool {
///   int.random(2) == 0
/// }
/// ```
///
/// [random-always-zero](https://github.com/alvivi/grice/blob/main/docs/RULES.md#random-always-zero)
/// in the rule reference.
pub fn random_always_zero() -> Rule {
  documented(random_always_zero.rule())
}

/// A built-in rule's entry in the catalogue of built-ins.
@internal
pub type Builtin {
  Builtin(
    rule: Rule,
    /// The one set it's in.
    set: BuiltinSet,
    /// The release that added it.
    added: Added,
    /// What it flags, in one line: its row of the rule reference's table.
    summary: String,
  )
}

/// The sets of built-in rules, each a function of this module.
@internal
pub type BuiltinSet {
  /// `default()`.
  DefaultSet
  /// `simplify()`.
  SimplifyPack
  /// `library()`.
  LibraryPack
  /// `preview()`.
  PreviewPack
}

/// When a built-in rule was added.
@internal
pub type Added {
  /// The release that first shipped it, such as "0.2.0".
  AddedIn(version: String)
  /// Not released yet.
  Unreleased
}

/// Every built-in rule once, in the order of the rule reference: the
/// default set, the simplify pack, the library pack, then the preview pack,
/// each in its own order.
@internal
pub fn builtins() -> List(Builtin) {
  [
    Builtin(
      rule: no_echo(),
      set: DefaultSet,
      added: AddedIn("0.2.0"),
      summary: "An `echo` left outside `test/` and `dev/`.",
    ),
    Builtin(
      rule: ineffective_double_comparison(),
      set: DefaultSet,
      added: AddedIn("0.2.0"),
      summary: "A comparison that the comparisons before it in its chain already decide.",
    ),
    Builtin(
      rule: no_length_for_emptiness(),
      set: DefaultSet,
      added: AddedIn("0.2.0"),
      summary: "`string.length` or `list.length` compared with 0 or 1 to check for emptiness.",
    ),
    Builtin(
      rule: check_then_assert(),
      set: DefaultSet,
      added: AddedIn("0.2.0"),
      summary: "A `Result` or an `Option` checked with a predicate, then `let assert`-ed where the check already proved its variant.",
    ),
    Builtin(
      rule: map_then_flatten(),
      set: SimplifyPack,
      added: AddedIn("0.3.0"),
      summary: "`result.map` then `result.flatten`, or `option.map` then `option.flatten`, for `result.try` or `option.then`.",
    ),
    Builtin(
      rule: list_map_then_flatten(),
      set: SimplifyPack,
      added: AddedIn("0.3.0"),
      summary: "`list.map` then `list.flatten`, for `list.flat_map`.",
    ),
    Builtin(
      rule: filter_then_length(),
      set: SimplifyPack,
      added: AddedIn("0.3.0"),
      summary: "`list.filter` then `list.length`, for `list.count`.",
    ),
    Builtin(
      rule: reverse_then_first(),
      set: SimplifyPack,
      added: AddedIn("0.3.0"),
      summary: "`list.reverse` then `list.first`, for `list.last`.",
    ),
    Builtin(
      rule: fold_plus(),
      set: SimplifyPack,
      added: AddedIn("0.3.0"),
      summary: "A `list.fold` that sums a list of ints from 0, for `int.sum`.",
    ),
    Builtin(
      rule: duplicate_guard_clause(),
      set: SimplifyPack,
      added: Unreleased,
      summary: "A clause with a guard whose patterns and guard repeat an earlier clause's, so it never runs.",
    ),
    Builtin(
      rule: all_clauses_identical(),
      set: SimplifyPack,
      added: Unreleased,
      summary: "A `case` whose clauses all give the same value, for that value.",
    ),
    Builtin(
      rule: constant_result_operation(),
      set: SimplifyPack,
      added: Unreleased,
      summary: "An operation whose result a constant operand decides, such as `e && False`, `!True`, or `e * 0` on Erlang, for its value.",
    ),
    Builtin(
      rule: self_assigned_field(),
      set: SimplifyPack,
      added: Unreleased,
      summary: "A field of a record update set to the value it already has, as in `Point(..point, x: point.x)`.",
    ),
    Builtin(
      rule: internal_type_in_public_api(),
      set: LibraryPack,
      added: AddedIn("0.4.0"),
      summary: "A public function, constant or constructor whose written signature names an internal type of the package.",
    ),
    Builtin(
      rule: needlessly_public_function(),
      set: LibraryPack,
      added: AddedIn("0.4.0"),
      summary: "A public function that isn't public API, which no other Gleam module of the project refers to.",
    ),
    Builtin(
      rule: constant_length_comparison(),
      set: PreviewPack,
      added: Unreleased,
      summary: "A length compared with a negative number, or with 0 by `>=` or `<`, whose result is always the same.",
    ),
    Builtin(
      rule: random_always_zero(),
      set: PreviewPack,
      added: Unreleased,
      summary: "`int.random(1)`, `int.random(0)` or `float.truncate(float.random())`, a random number that is always 0.",
    ),
  ]
}

// The rules of the catalogue in `set`, in its order.
fn in_set(set: BuiltinSet) -> List(Rule) {
  builtins()
  |> list.filter(fn(entry) { entry.set == set })
  |> list.map(fn(entry) { entry.rule })
}

const built_in_prefix = "grice_rules/"

const rule_reference = "https://github.com/alvivi/grice/blob/main/docs/RULES.md#"

// `built_in` marked as a built-in, with its documentation URL: its section
// of the rule reference on the main branch, whose anchor is its code
// without `grice_rules/`.
fn documented(built_in: Rule) -> Rule {
  let name =
    string.drop_start(rule.code(built_in), string.length(built_in_prefix))
  built_in
  |> rule.with_url(rule_reference <> name)
  |> rule.built_in
}
