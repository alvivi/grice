//// Compares a change's benchmark results with its base's. Milliseconds
//// compare only on one machine at one time, so CI runs both sides on one
//// runner, alternating, and then:
////
//// ```sh
//// gleam run -m grice/bench/compare -- \
////   --base base-1.json --base base-2.json \
////   --head head-1.json --head head-2.json
//// ```
////
//// Each side's passes are pooled across its files, and each number is the
//// median of the pooled passes. It prints a report in Markdown and exits 1
//// when a scenario's total milliseconds are more than `limit_percent` of
//// the base's. Reductions and peak memory are reported, never checked:
//// the benchmark's budgets check reductions, and memory may grow on
//// purpose.
////
//// When a base file is missing, as for a base older than the benchmark's
//// `--json` or one whose run failed, or holds another version of the
//// results, it reports that nothing was compared and exits 0; a file that
//// isn't benchmark results exits 2. When the files measured different
//// corpora, by their totals or their pins, it reports the comparison but
//// checks no limit, since a change of workload isn't a regression. Only a
//// scenario with a base time to compare with is checked: one both sides
//// measured, whose base total isn't 0.

import gleam/bool
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import grice/bench/results.{type Medians, type Results}
import grice/internal/platform
import simplifile

/// A scenario fails when its total milliseconds are more than this
/// percentage of the base's.
pub const limit_percent = 125

pub fn main() -> Nil {
  case arguments(platform.arguments(), [], []) {
    Ok(#(base, head)) -> run(base, head)
    Error(Nil) ->
      fail(
        "usage: gleam run -m grice/bench/compare -- --base <path> [--base <path>]... --head <path> [--head <path>]...",
      )
  }
}

fn arguments(
  given: List(String),
  base: List(String),
  head: List(String),
) -> Result(#(List(String), List(String)), Nil) {
  case given {
    [] if base != [] && head != [] ->
      Ok(#(list.reverse(base), list.reverse(head)))
    ["--base", path, ..rest] -> arguments(rest, [path, ..base], head)
    ["--head", path, ..rest] -> arguments(rest, base, [path, ..head])
    _ -> Error(Nil)
  }
}

fn run(base_paths: List(String), head_paths: List(String)) -> Nil {
  let base_missing =
    ", as it is for a base older than the benchmark's `--json`, or one whose run failed"
  case read_all(head_paths, ""), read_all(base_paths, base_missing) {
    Error(Unusable(problem)), _ | Error(Absent(problem)), _ -> fail(problem)
    Ok(_), Error(Unusable(problem)) -> fail(problem)
    Ok(_), Error(Absent(problem)) ->
      io.println("Nothing was compared: " <> problem)
    Ok(head), Ok(base) ->
      case compare(base, head) {
        Error(problem) -> fail(problem)
        Ok(comparison) -> {
          io.println(render(comparison))
          case comparison.verdict {
            Slower(_) -> platform.exit(1)
            DifferentCorpora | NothingToCompare | WithinLimit -> Nil
          }
        }
      }
  }
}

fn fail(problem: String) -> Nil {
  io.println_error("grice bench compare: " <> problem)
  platform.exit(2)
}

// Why a results file can't be compared: it's absent, or of another
// version, which a base can be and leaves nothing to compare; or it's
// unusable, which fails.
type Problem {
  Absent(String)
  Unusable(String)
}

// Every file read, or the first problem: an unusable file before an
// absent one, wherever each is. `missing` explains a missing file.
fn read_all(
  paths: List(String),
  missing: String,
) -> Result(List(Results), Problem) {
  let outcomes = list.map(paths, read_one(_, missing))
  use first <- result.try_recover(result.all(outcomes))
  list.find_map(outcomes, fn(outcome) {
    case outcome {
      Error(Unusable(_) as problem) -> Ok(problem)
      _ -> Error(Nil)
    }
  })
  |> result.unwrap(first)
  |> Error
}

fn read_one(path: String, missing: String) -> Result(Results, Problem) {
  let quoted = "`" <> path <> "`"
  use text <- result.try(case simplifile.read(path) {
    Ok(text) -> Ok(text)
    Error(simplifile.Enoent) ->
      Error(Absent(quoted <> " is missing" <> missing <> "."))
    Error(error) ->
      Error(Unusable(
        "can't read " <> quoted <> ": " <> simplifile.describe_error(error),
      ))
  })
  case results.parse(text) {
    Ok(read) -> Ok(read)
    Error(results.Malformed) ->
      Error(Unusable(quoted <> " isn't benchmark results."))
    Error(results.OtherVersion(version)) ->
      Error(Absent(
        quoted
        <> " holds version "
        <> int.to_string(version)
        <> " of the benchmark results, and this comparison reads version "
        <> int.to_string(results.version)
        <> ".",
      ))
  }
}

// Comparing

/// Two sides' results, compared scenario by scenario.
pub type Comparison {
  Comparison(
    target: String,
    runtime: String,
    /// The head's scenarios in its order, each with the base's medians if
    /// the base measured it too.
    rows: List(Row),
    /// The most that one side's runs differ from one another in a
    /// scenario's total milliseconds, as a percentage, when a side has
    /// more than one run.
    spread: Option(Int),
    verdict: Verdict,
  )
}

/// What the limit made of the comparison. It applies to each scenario
/// with a base time to compare with: both sides measured it, and the
/// base's total isn't 0.
pub type Verdict {
  /// The files measured different corpora, so no limit was checked.
  DifferentCorpora
  /// No scenario has a base time to compare with.
  NothingToCompare
  /// Every scenario with a base time is within the limit.
  WithinLimit
  /// Each scenario over the limit, with its total milliseconds in tenths
  /// of a percent of the base's.
  Slower(List(#(String, Int)))
}

pub type Row {
  Row(name: String, base: Option(Medians), head: Medians)
}

/// Compare the pooled passes of `base` with those of `head`, which must
/// all be of one target.
pub fn compare(
  base: List(Results),
  head: List(Results),
) -> Result(Comparison, String) {
  let all = list.append(base, head)
  use first <- result.try(
    list.first(head) |> result.replace_error("there are no head results."),
  )
  use <- bool.guard(
    when: list.any(all, fn(read) { read.target != first.target }),
    return: Error("the results are from more than one target."),
  )
  let corpus = fn(read: Results) {
    #(read.packages, read.modules, read.lines, read.pins)
  }
  let checked = list.all(all, fn(read) { corpus(read) == corpus(first) })
  let rows =
    list.map(scenario_names(head), fn(name) {
      let base = case passes_of(base, name) {
        [] -> None
        passes -> Some(results.medians(passes))
      }
      Row(name:, base:, head: results.medians(passes_of(head, name)))
    })
  let compared =
    list.filter_map(rows, fn(row) {
      case row.base {
        Some(base) if base.total > 0 -> Ok(#(row.name, base.total, row.head))
        _ -> Error(Nil)
      }
    })
  let slower = {
    use #(name, base, head) <- list.filter_map(compared)
    // In tenths, never shown as the limit itself.
    case head.total * 100 > base * limit_percent {
      True ->
        Ok(#(name, int.max(head.total * 1000 / base, limit_percent * 10 + 1)))
      False -> Error(Nil)
    }
  }
  let verdict = case checked, compared, slower {
    False, _, _ -> DifferentCorpora
    True, [], _ -> NothingToCompare
    True, _, [] -> WithinLimit
    True, _, slower -> Slower(slower)
  }
  Ok(Comparison(
    target: first.target,
    runtime: first.runtime,
    rows:,
    spread: spread(base, head),
    verdict:,
  ))
}

fn scenario_names(side: List(Results)) -> List(String) {
  side
  |> list.flat_map(fn(read) { list.map(read.scenarios, fn(s) { s.name }) })
  |> list.unique
}

fn passes_of(side: List(Results), name: String) -> List(results.Pass) {
  use read <- list.flat_map(side)
  use scenario <- list.flat_map(read.scenarios)
  case scenario.name == name {
    True -> scenario.passes
    False -> []
  }
}

// For each side with several runs and each scenario, how far apart the
// runs' median totals are, as a percentage of the smallest.
fn spread(base: List(Results), head: List(Results)) -> Option(Int) {
  [base, head]
  |> list.flat_map(fn(side) {
    use name <- list.filter_map(scenario_names(side))
    let totals =
      list.filter_map(side, fn(read) {
        case passes_of([read], name) {
          [] -> Error(Nil)
          passes -> Ok(results.medians(passes).total)
        }
      })
      |> list.sort(int.compare)
    case totals, list.last(totals) {
      [low, _, ..], Ok(high) if low > 0 -> Ok({ high - low } * 100 / low)
      _, _ -> Error(Nil)
    }
  })
  |> list.max(int.compare)
  |> option.from_result
}

// Rendering

/// The comparison as Markdown, for a CI job's summary.
pub fn render(comparison: Comparison) -> String {
  let counters =
    list.any(comparison.rows, fn(row) {
      option.is_some(row.head.load.reductions)
    })
  let columns = [
    #("total ms", fn(m: Medians) { Some(m.total) }, 1),
    #("load ms", fn(m: Medians) { Some(m.load.milliseconds) }, 1),
    #("lint ms", fn(m: Medians) { Some(m.lint.milliseconds) }, 1),
    ..case counters {
      True -> [
        #("load kred", fn(m: Medians) { m.load.reductions }, 1000),
        #("lint kred", fn(m: Medians) { m.lint.reductions }, 1000),
        #("peak MB", fn(m: Medians) { m.peak }, 1_000_000),
      ]
      False -> []
    }
  ]
  let line = fn(cells) { "| " <> string.join(cells, " | ") <> " |" }
  let table = [
    line(["scenario", ..list.map(columns, fn(column) { column.0 })]),
    "|:--" <> string.repeat("|--:", list.length(columns)) <> "|",
    ..list.map(comparison.rows, fn(row) {
      line([
        row.name,
        ..list.map(columns, fn(column) {
          let #(_, value, scale) = column
          cell(option.then(row.base, value), value(row.head), scale)
        })
      ])
    })
  ]
  let spread = case comparison.spread {
    Some(percent) -> [
      "The runs of one side differ by up to "
      <> int.to_string(percent)
      <> "% in a scenario's total milliseconds.",
    ]
    None -> []
  }
  let limit = int.to_string(limit_percent) <> "%"
  let verdict = case comparison.verdict {
    DifferentCorpora -> [
      "The files measured different corpora, so no limit was checked.",
    ]
    NothingToCompare -> [
      "No scenario has a base time to compare with, so no limit was checked.",
    ]
    WithinLimit -> [
      "Every scenario with a base time to compare with is within "
      <> limit
      <> " of it.",
    ]
    Slower(slower) ->
      list.map(slower, fn(slower) {
        "**Slower:** `"
        <> slower.0
        <> "` took "
        <> int.to_string(slower.1 / 10)
        <> "."
        <> int.to_string(slower.1 % 10)
        <> "% of the base's total milliseconds; the limit is "
        <> limit
        <> "."
      })
  }
  [
    "### Benchmark on "
      <> comparison.target
      <> " ("
      <> comparison.runtime
      <> ")",
    "Each number is the median of one side's passes, pooled over its runs, base → head.",
    string.join(table, "\n"),
    ..list.append(spread, verdict)
  ]
  |> string.join("\n\n")
}

// `base → head (change)` in units of `scale`, or the head's alone when
// the base has none.
fn cell(base: Option(Int), head: Option(Int), scale: Int) -> String {
  let show = fn(value) { int.to_string(value / scale) }
  case base, head {
    Some(base), Some(head) if base > 0 -> {
      let percent = { head - base } * 100 / base
      let sign = case percent > 0 {
        True -> "+"
        False -> ""
      }
      show(base)
      <> " → "
      <> show(head)
      <> " ("
      <> sign
      <> int.to_string(percent)
      <> "%)"
    }
    Some(base), Some(head) -> show(base) <> " → " <> show(head)
    None, Some(head) -> "new: " <> show(head)
    _, None -> "none"
  }
}
