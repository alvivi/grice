import gleam/option.{None, Some}
import gleam/string
import grice/bench/results.{type Results, Cost, Pass, Results, Scenario}

pub fn results_read_back_as_written_test() {
  assert results.parse(results.to_json(written(counted: True)))
    == Ok(written(counted: True))
  assert results.parse(results.to_json(written(counted: False)))
    == Ok(written(counted: False))
}

pub fn results_of_another_version_are_told_apart_test() {
  let json = results.to_json(written(counted: True))
  let other = string.replace(json, "\"version\":1", "\"version\":2")
  assert results.parse(other) == Error(results.OtherVersion(2))
  assert results.parse("{}") == Error(results.Malformed)
  assert results.parse("not json") == Error(results.Malformed)
}

pub fn results_with_nothing_measured_are_malformed_test() {
  let no_scenarios = Results(..written(counted: True), scenarios: [])
  assert results.parse(results.to_json(no_scenarios))
    == Error(results.Malformed)
  let no_passes =
    Results(..written(counted: True), scenarios: [
      Scenario(name: "none", passes: []),
    ])
  assert results.parse(results.to_json(no_passes)) == Error(results.Malformed)
}

pub fn median_takes_the_mean_of_the_middle_two_test() {
  assert results.median([3, 1, 2]) == 2
  assert results.median([4, 1, 3, 2]) == 2
  assert results.median([10, 20]) == 15
  assert results.median([]) == 0
}

// A run's results, whose phases count reductions and peak memory when
// `counted` is set, as on Erlang.
fn written(counted counted: Bool) -> Results {
  let count = fn(value) {
    case counted {
      True -> Some(value)
      False -> None
    }
  }
  let cost = Cost(milliseconds: 250, reductions: count(11_000_000))
  let peak_bytes = count(88_000_000)
  Results(
    target: "erlang",
    runtime: "OTP 28",
    gleam: "1.19.2",
    girard: "4.0.2",
    packages: 17,
    modules: 101,
    lines: 46_378,
    pins: ["argv@1.1.0", "glance@7.0.0"],
    scenarios: [
      Scenario(name: "none", passes: [
        Pass(load: cost, lint: cost, peak_bytes:),
        Pass(load: cost, lint: Cost(..cost, milliseconds: 260), peak_bytes:),
      ]),
    ],
  )
}
