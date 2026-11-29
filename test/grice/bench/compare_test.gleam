import birdie
import gleam/list
import gleam/option.{None, Some}
import grice/bench/compare
import grice/bench/results.{type Results, Cost, Pass, Results, Scenario}

// The comparison

pub fn a_scenario_over_the_limit_is_slower_test() {
  let base = [
    run(erlang: True, typed_lint: [1000, 1000, 1000]),
    run(erlang: True, typed_lint: [1000, 1000, 1000]),
  ]
  // `typed`'s total is its load, 200, and its lint.
  let head = [
    run(erlang: True, typed_lint: [1400, 1400, 1400]),
    run(erlang: True, typed_lint: [1400, 1400, 1400]),
  ]
  let assert Ok(comparison) = compare.compare(base, head)
  assert comparison.verdict == compare.Slower([#("typed", 1333)])
}

pub fn a_scenario_within_the_limit_passes_test() {
  let base = [run(erlang: True, typed_lint: [1000, 1000, 1000])]
  let head = [run(erlang: True, typed_lint: [1200, 1200, 1200])]
  let assert Ok(comparison) = compare.compare(base, head)
  assert comparison.verdict == compare.WithinLimit
}

pub fn the_limit_itself_passes_and_anything_over_it_fails_test() {
  // `typed`'s total is its load, 200, and its lint: 1,000 for the base.
  let base = [run(erlang: True, typed_lint: [800, 800, 800])]
  let at_the_limit = [run(erlang: True, typed_lint: [1050, 1050, 1050])]
  let assert Ok(comparison) = compare.compare(base, at_the_limit)
  assert comparison.verdict == compare.WithinLimit
  let just_over = [run(erlang: True, typed_lint: [1051, 1051, 1051])]
  let assert Ok(comparison) = compare.compare(base, just_over)
  assert comparison.verdict == compare.Slower([#("typed", 1251)])
  // 2,501 against 2,000 is 125.05%, shown as over the limit.
  let base = [run(erlang: True, typed_lint: [1800, 1800, 1800])]
  let barely_over = [run(erlang: True, typed_lint: [2301, 2301, 2301])]
  let assert Ok(comparison) = compare.compare(base, barely_over)
  assert comparison.verdict == compare.Slower([#("typed", 1251)])
}

pub fn different_corpora_check_no_limit_test() {
  let base = [run(erlang: True, typed_lint: [1000, 1000, 1000])]
  let slower = run(erlang: True, typed_lint: [5000, 5000, 5000])
  let assert Ok(comparison) =
    compare.compare(base, [Results(..slower, modules: 102)])
  assert comparison.verdict == compare.DifferentCorpora
  // The same totals over other pins are another corpus too.
  let assert Ok(comparison) =
    compare.compare(base, [Results(..slower, pins: ["argv@1.2.0"])])
  assert comparison.verdict == compare.DifferentCorpora
}

pub fn a_scenario_only_the_head_measured_is_not_checked_test() {
  let base = [run(erlang: True, typed_lint: [1000])]
  let head = run(erlang: True, typed_lint: [9000])
  let renamed =
    list.map(head.scenarios, fn(scenario) {
      Scenario(..scenario, name: scenario.name <> "-renamed")
    })
  let assert Ok(comparison) =
    compare.compare(base, [Results(..head, scenarios: renamed)])
  assert comparison.verdict == compare.NothingToCompare
}

pub fn results_of_two_targets_are_not_compared_test() {
  let base = [run(erlang: False, typed_lint: [1000])]
  let head = [run(erlang: True, typed_lint: [1000])]
  assert compare.compare(base, head)
    == Error("the results are from more than one target.")
}

pub fn comparison_report_test() {
  let base = [
    run(erlang: True, typed_lint: [1000, 1020, 980]),
    run(erlang: True, typed_lint: [1040, 1060, 1050]),
  ]
  let head = [
    run(erlang: True, typed_lint: [1500, 1520, 1480]),
    run(erlang: True, typed_lint: [1490, 1510, 1500]),
  ]
  let assert Ok(comparison) = compare.compare(base, head)
  compare.render(comparison)
  |> birdie.snap(title: "the benchmark comparison's report")
}

// Helpers

// One run's results: a `none` scenario that costs the same every pass,
// and a `typed` one whose lint takes the given milliseconds in each pass.
// On Erlang, every phase counts reductions and peak memory.
fn run(erlang erlang: Bool, typed_lint typed_lint: List(Int)) -> Results {
  let counted = fn(value) {
    case erlang {
      True -> Some(value)
      False -> None
    }
  }
  let cost = fn(milliseconds) {
    Cost(milliseconds:, reductions: counted(milliseconds * 40_000))
  }
  let pass = fn(lint) {
    Pass(
      load: cost(200),
      lint: cost(lint),
      peak_bytes: counted(80_000_000 + lint * 10_000),
    )
  }
  Results(
    target: case erlang {
      True -> "erlang"
      False -> "javascript"
    },
    runtime: case erlang {
      True -> "OTP 28"
      False -> "Node 24.11.1"
    },
    gleam: "1.19.2",
    girard: "4.0.2",
    packages: 17,
    modules: 101,
    lines: 46_378,
    pins: ["argv@1.1.0", "glance@7.0.0"],
    scenarios: [
      Scenario(name: "none", passes: list.map(typed_lint, fn(_) { pass(150) })),
      Scenario(name: "typed", passes: list.map(typed_lint, pass)),
    ],
  )
}
