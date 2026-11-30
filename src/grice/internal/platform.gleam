//// What a run needs from the runtime: the arguments, the environment, the
//// terminal, a clock, a way to exit, and on Erlang a heap for the command
//// line's process.
////
//// Each has an Erlang and a JavaScript implementation, for Node. Only
//// Erlang counts reductions and tunes the heap.

import argv
import gleam/option
import grice/internal/stats.{type Sample}

/// The minimum heap `tune_heap` requests, in words: about the working set
/// of a typical run, so building a project doesn't collect garbage at every
/// step the heap grows by. OTP rounds it up to one of its heap sizes.
pub const cli_heap_words = 1_000_000

/// Give the calling process a minimum heap of at least `cli_heap_words` on
/// Erlang, unless it already has a larger one, such as one set with
/// `ERL_FLAGS='+hms ...'`. It does nothing on JavaScript. Two entry points
/// call it first: the command line's, `grice.run`, and the benchmark's
/// `main`, which tunes its heap as the command line does. The library API
/// runs in its caller's process, whose heap is the caller's choice.
pub fn tune_heap() -> Nil {
  raise_min_heap(cli_heap_words)
}

/// The arguments after the program name. `gleam run` passes on what comes
/// after its own `--`.
pub fn arguments() -> List(String) {
  argv.load().arguments
}

/// The value of the environment variable with the given name, or
/// `Error(Nil)` when it isn't set.
@external(erlang, "grice_ffi", "variable")
@external(javascript, "../../grice_ffi.mjs", "variable")
pub fn variable(name: String) -> Result(String, Nil)

/// Whether standard output is a terminal. When the runtime can't tell, it
/// isn't.
@external(erlang, "grice_ffi", "stdout_is_terminal")
@external(javascript, "../../grice_ffi.mjs", "stdout_is_terminal")
pub fn stdout_is_terminal() -> Bool

/// The monotonic clock, and on Erlang the reductions every process has
/// made.
pub fn sample() -> Sample {
  stats.Sample(
    milliseconds: milliseconds(),
    reductions: option.from_result(reductions()),
  )
}

/// Stop the program with the given exit status, once everything written so
/// far is out. On Erlang it stops right away. On JavaScript it returns,
/// and the program ends with the status once `main` returns, so call it
/// last.
@external(erlang, "grice_ffi", "exit")
@external(javascript, "../../grice_ffi.mjs", "exit")
pub fn exit(code: Int) -> Nil

@external(erlang, "grice_ffi", "milliseconds")
@external(javascript, "../../grice_ffi.mjs", "milliseconds")
fn milliseconds() -> Int

// Only Erlang counts reductions.
@external(erlang, "grice_ffi", "reductions")
fn reductions() -> Result(Int, Nil) {
  Error(Nil)
}

// A foreign function on JavaScript too: a Gleam body that only returns
// `Nil` would make the call in `grice.run` an unused value there.
@external(erlang, "grice_ffi", "raise_min_heap")
@external(javascript, "../../grice_ffi.mjs", "raise_min_heap")
fn raise_min_heap(words: Int) -> Nil
