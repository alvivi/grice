//// Tests for what a run reads from the runtime, on both targets: the
//// environment and the clock; and on Erlang, the heap the command line
//// tunes, each case in a process of its own, so no test's heap depends on
//// another's.

import gleam/option
import grice/internal/platform
import grice/support

pub fn a_variable_that_is_set_has_its_value_test() {
  // Every test run has a `PATH`.
  let assert Ok(_path) = platform.variable("PATH")
}

// On JavaScript, the environment is an object, whose inherited properties
// such as `toString` aren't variables.
pub fn a_variable_that_isnt_set_is_an_error_test() {
  assert platform.variable("GRICE_TEST_NEVER_SET") == Error(Nil)
  assert platform.variable("toString") == Error(Nil)
}

pub fn only_erlang_counts_reductions_test() {
  let first = platform.sample()
  let second = platform.sample()
  assert second.milliseconds >= first.milliseconds
  assert option.is_some(first.reductions) == support.is_erlang()
}

// The heap
//
// Only Erlang has a heap to tune. OTP rounds a requested minimum up to one
// of its heap sizes, so a minimum is checked to be at least the request.

@target(erlang)
pub fn tune_heap_raises_the_default_minimum_test() {
  let words =
    in_new_process(fn() {
      platform.tune_heap()
      min_heap_size()
    })
  assert words >= platform.cli_heap_words
}

@target(erlang)
pub fn tune_heap_keeps_a_larger_minimum_test() {
  let #(before, after) =
    in_new_process(fn() {
      set_min_heap_size(4 * platform.cli_heap_words)
      let before = min_heap_size()
      platform.tune_heap()
      #(before, min_heap_size())
    })
  assert before > platform.cli_heap_words
  assert after == before
}

@target(erlang)
@external(erlang, "grice_test_ffi", "in_new_process")
fn in_new_process(run: fn() -> a) -> a

@target(erlang)
@external(erlang, "grice_test_ffi", "min_heap_size")
fn min_heap_size() -> Int

@target(erlang)
@external(erlang, "grice_test_ffi", "set_min_heap_size")
fn set_min_heap_size(words: Int) -> Nil
