//// What a benchmark run measured, as `gleam run -m grice/bench -- --json
//// <path>` writes it and `grice/bench/compare` reads it. It keeps every
//// measured pass of every scenario, so passes from several runs can be
//// pooled, and the medians, for a reader that wants one number:
////
//// ```json
//// {
////   "version": 1,
////   "target": "erlang",
////   "runtime": "OTP 28",
////   "gleam": "1.19.2",
////   "girard": "4.0.2",
////   "corpus": {
////     "packages": 17,
////     "modules": 101,
////     "lines": 46378,
////     "pins": ["argv@1.1.0", "directories@1.2.0"]
////   },
////   "scenarios": [
////     {
////       "name": "none",
////       "median": {
////         "load": COST,
////         "lint": COST,
////         "total_milliseconds": 468,
////         "peak_bytes": 210000000
////       },
////       "passes": [{ "load": COST, "lint": COST, "peak_bytes": 210000000 }]
////     }
////   ]
//// }
//// ```
////
//// where a `COST` is `{ "milliseconds": 267, "reductions": 11529000 }`,
//// `reductions` and `peak_bytes` are `null` on JavaScript, and `median`
//// holds what `Medians` describes. A change to the shape bumps `version`,
//// and a reader skips a version it doesn't know.

import gleam/dynamic/decode.{type Decoder}
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option}

/// The version of the shape this module writes and reads.
pub const version = 1

pub type Results {
  Results(
    /// `erlang` or `javascript`.
    target: String,
    /// Such as `OTP 28` or `Node 24.11.1`.
    runtime: String,
    gleam: String,
    girard: String,
    packages: Int,
    modules: Int,
    lines: Int,
    /// Every package the corpus pins, as `name@version`.
    pins: List(String),
    scenarios: List(Scenario),
  )
}

pub type Scenario {
  Scenario(name: String, passes: List(Pass))
}

/// What one pass cost: each phase, and the pass's peak memory, `None` on a
/// runtime that doesn't measure it, such as JavaScript.
pub type Pass {
  Pass(load: Cost, lint: Cost, peak_bytes: Option(Int))
}

/// What one phase of a pass cost. `reductions` is `None` on a runtime that
/// doesn't count them.
pub type Cost {
  Cost(milliseconds: Int, reductions: Option(Int))
}

/// The medians of some passes of one scenario: of each field of each
/// phase's cost on its own, of a pass's total milliseconds, load and lint
/// together, and of its peak memory. A counter has a median only when
/// every pass counts it.
pub type Medians {
  Medians(load: Cost, lint: Cost, total: Int, peak: Option(Int))
}

pub fn medians(passes: List(Pass)) -> Medians {
  Medians(
    load: median_cost(list.map(passes, fn(pass) { pass.load })),
    lint: median_cost(list.map(passes, fn(pass) { pass.lint })),
    total: median(
      list.map(passes, fn(pass) {
        pass.load.milliseconds + pass.lint.milliseconds
      }),
    ),
    peak: median_of_counted(list.map(passes, fn(pass) { pass.peak_bytes })),
  )
}

fn median_cost(costs: List(Cost)) -> Cost {
  Cost(
    milliseconds: median(list.map(costs, fn(cost) { cost.milliseconds })),
    reductions: median_of_counted(list.map(costs, fn(cost) { cost.reductions })),
  )
}

fn median_of_counted(values: List(Option(Int))) -> Option(Int) {
  values |> option.all |> option.map(median)
}

/// The middle value, or the mean of the two middle values of an even
/// number of them. 0 for none.
pub fn median(values: List(Int)) -> Int {
  let sorted = list.sort(values, int.compare)
  let length = list.length(sorted)
  case list.drop(sorted, { length - 1 } / 2) {
    [low, high, ..] if length % 2 == 0 -> { low + high } / 2
    [middle, ..] -> middle
    [] -> 0
  }
}

// Writing

pub fn to_json(results: Results) -> String {
  json.object([
    #("version", json.int(version)),
    #("target", json.string(results.target)),
    #("runtime", json.string(results.runtime)),
    #("gleam", json.string(results.gleam)),
    #("girard", json.string(results.girard)),
    #(
      "corpus",
      json.object([
        #("packages", json.int(results.packages)),
        #("modules", json.int(results.modules)),
        #("lines", json.int(results.lines)),
        #("pins", json.array(results.pins, json.string)),
      ]),
    ),
    #("scenarios", json.array(results.scenarios, scenario_to_json)),
  ])
  |> json.to_string
}

fn scenario_to_json(scenario: Scenario) -> Json {
  let medians = medians(scenario.passes)
  json.object([
    #("name", json.string(scenario.name)),
    #(
      "median",
      json.object([
        #("load", cost_to_json(medians.load)),
        #("lint", cost_to_json(medians.lint)),
        #("total_milliseconds", json.int(medians.total)),
        #("peak_bytes", json.nullable(medians.peak, json.int)),
      ]),
    ),
    #(
      "passes",
      json.array(scenario.passes, fn(pass) {
        json.object([
          #("load", cost_to_json(pass.load)),
          #("lint", cost_to_json(pass.lint)),
          #("peak_bytes", json.nullable(pass.peak_bytes, json.int)),
        ])
      }),
    ),
  ])
}

fn cost_to_json(cost: Cost) -> Json {
  json.object([
    #("milliseconds", json.int(cost.milliseconds)),
    #("reductions", json.nullable(cost.reductions, json.int)),
  ])
}

// Reading

/// Why a document couldn't be read.
pub type ReadError {
  /// It isn't JSON of the shape this module writes, or it has a scenario
  /// with no passes or no scenario at all, which a run never writes.
  Malformed
  /// It is results of another version of the shape.
  OtherVersion(version: Int)
}

/// The results in `text`, which must be of this module's `version`. The
/// medians are left out: a reader works them out from the passes.
pub fn parse(text: String) -> Result(Results, ReadError) {
  let version_decoder = decode.at(["version"], decode.int)
  case json.parse(text, version_decoder) {
    Ok(found) if found == version ->
      case json.parse(text, decoder()) {
        Ok(Results(scenarios: [_, ..] as scenarios, ..) as read) ->
          case list.any(scenarios, fn(scenario) { scenario.passes == [] }) {
            True -> Error(Malformed)
            False -> Ok(read)
          }
        _ -> Error(Malformed)
      }
    Ok(found) -> Error(OtherVersion(found))
    Error(_) -> Error(Malformed)
  }
}

fn decoder() -> Decoder(Results) {
  use target <- decode.field("target", decode.string)
  use runtime <- decode.field("runtime", decode.string)
  use gleam <- decode.field("gleam", decode.string)
  use girard <- decode.field("girard", decode.string)
  use packages <- decode.subfield(["corpus", "packages"], decode.int)
  use modules <- decode.subfield(["corpus", "modules"], decode.int)
  use lines <- decode.subfield(["corpus", "lines"], decode.int)
  use pins <- decode.subfield(["corpus", "pins"], decode.list(decode.string))
  use scenarios <- decode.field("scenarios", decode.list(scenario_decoder()))
  decode.success(Results(
    target:,
    runtime:,
    gleam:,
    girard:,
    packages:,
    modules:,
    lines:,
    pins:,
    scenarios:,
  ))
}

fn scenario_decoder() -> Decoder(Scenario) {
  use name <- decode.field("name", decode.string)
  use passes <- decode.field("passes", decode.list(pass_decoder()))
  decode.success(Scenario(name:, passes:))
}

fn pass_decoder() -> Decoder(Pass) {
  use load <- decode.field("load", cost_decoder())
  use lint <- decode.field("lint", cost_decoder())
  use peak_bytes <- decode.field("peak_bytes", decode.optional(decode.int))
  decode.success(Pass(load:, lint:, peak_bytes:))
}

fn cost_decoder() -> Decoder(Cost) {
  use milliseconds <- decode.field("milliseconds", decode.int)
  use reductions <- decode.field("reductions", decode.optional(decode.int))
  decode.success(Cost(milliseconds:, reductions:))
}
