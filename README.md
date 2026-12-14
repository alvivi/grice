# grice

[![CI](https://github.com/alvivi/grice/actions/workflows/ci.yml/badge.svg)](https://github.com/alvivi/grice/actions/workflows/ci.yml)

A type-aware linter for Gleam, with clear, compiler-style diagnostics.

## Why?

Gleam already has a strict compiler, and grice never repeats what
`gleam build` reports. What a linter can add is the house rules a team wants
as a CI gate: "no `io` in `view`", "every handler returns our `AppError`",
"don't call `wisp.log_*` outside `web/`". Many of those can't be written
correctly from syntax alone, because they depend on what an expression's type
is or which definition a name refers to.

grice is built for that:

- **Type-aware.** Rules can ask [girard](https://hexdocs.pm/girard) for the
  inferred type of any expression and for the definition any name or field
  access resolved to. When [girard](https://hexdocs.pm/girard) has no
  answer, a rule stays silent rather than guessing: a missed warning is
  cheaper than a false one.
- **Compiler-style diagnostics.** Output follows the Gleam compiler's
  layout, and the messages say what is wrong, why it matters and how to fix
  it. Every diagnostic has a stable rule code, and there is a versioned JSON
  form for tools.
- **Rules are Gleam code.** The rule set and its severities are ordinary Gleam
  values, checked by the compiler. `gleam.toml` holds only paths and ignores,
  and grice rejects configuration it doesn't understand instead of ignoring
  it.
- **Fast by construction.** Each file is parsed once, modules are linted in
  parallel, and type inference only runs when an enabled rule needs it.

## Usage

grice runs on Erlang or on JavaScript, with Node. `gleam run` compiles a
module for the target of the package it belongs to, unless `--target`
names another: a project's own entry module runs on the project's target,
and `grice`, a module of grice's, which sets no target, runs on Erlang.

### Adding grice

grice is a dev dependency: your code doesn't depend on it, only your lint
runs do. grice won't be on Hex until 1.0. Until then, each release is a tag
on GitHub, which you add to `[dev_dependencies]` in your `gleam.toml`:

```toml
[dev_dependencies]
grice = { git = "https://github.com/alvivi/grice.git", ref = "v0.5.0" }
```

### Running the built-in rules

`gleam run -m grice` runs grice's default rule set. Each rule reports a
warning:

- `grice_rules/no-echo`: an `echo` left outside `test/` and `dev/`.
- `grice_rules/ineffective-double-comparison`: a comparison that the ones
  before it in a chain of `&&` or `||` already decide, such as a range
  written the wrong way round.
- `grice_rules/no-length-for-emptiness`: `string.length` or `list.length`
  compared with 0 or 1, or matched on 0, to check for emptiness.
- `grice_rules/check-then-assert`: a `Result` or an `Option` checked with a
  predicate, then `let assert`-ed where the check already proved it.

[Built-in rules](https://github.com/alvivi/grice/blob/main/docs/RULES.md)
describes each rule, what it leaves alone and why, and how to change its
severity or turn it off.

```sh
gleam run -m grice
```

grice lints the project of the nearest `gleam.toml`, from the working
directory upwards, and prints its diagnostics and a summary. Options go
after `--`, which ends `gleam`'s own options:

```sh
gleam run -m grice -- --format json
```

This runs grice on Erlang, whatever the project's target. To run the
built-in rules on Node, name the target:

```sh
gleam run --target javascript -m grice
```

The simplify pack is a second set of built-in rules, which
`gleam run -m grice` doesn't run: code that is correct but takes the long
way round, where shorter code does the same, one standard library function
or less code, with the same result on the target grice lints for. Code
also built for JavaScript can see a difference in fold-plus's rewrite and
constant-result-operation's products, as their sections of the reference
say:

- `grice_rules/map-then-flatten`: `result.map` then `result.flatten`, or
  `option.map` then `option.flatten`, for `result.try` or `option.then`.
- `grice_rules/list-map-then-flatten`: `list.map` then `list.flatten`, for
  `list.flat_map`.
- `grice_rules/filter-then-length`: `list.filter` then `list.length`, for
  `list.count`.
- `grice_rules/reverse-then-first`: `list.reverse` then `list.first`, for
  `list.last`.
- `grice_rules/fold-plus`: a `list.fold` that sums a list of ints from 0,
  for `int.sum`.
- `grice_rules/duplicate-guard-clause`: a clause with a guard whose
  patterns and guard repeat an earlier clause's, so it never runs.
- `grice_rules/all-clauses-identical`: a `case` whose clauses all give the
  same value, for that value.
- `grice_rules/constant-result-operation`: an operation whose result a
  constant operand decides, such as `e && False`, `!True`, or `e * 0` on
  Erlang, for its value.
- `grice_rules/self-assigned-field`: a field of a record update set to the
  value it already has, as in `Point(..point, x: point.x)`.

To run it, add `rules.simplify()` to the default set in an entry module of
your own, as [Running your own rules](#running-your-own-rules) shows:

```gleam
grice.run(list.append(rules.default(), rules.simplify()))
```

The library pack is a third set, for a package published to Hex, whose
rules report only on `src/`:

- `grice_rules/internal-type-in-public-api`: a public function, constant
  or constructor whose written signature names an internal type of the
  package, which the compiler leaves to a planned warning: a public custom
  type of an internal module or marked `@internal`, or a type alias that
  isn't public API (private, marked `@internal` or in an internal module)
  whose definition names an internal type.
- `grice_rules/needlessly-public-function`: a public function that isn't
  public API, since its module is internal or it's marked `@internal`,
  which no other Gleam module of the project refers to, tests included.
  It reads the whole project;
  [Built-in rules](https://github.com/alvivi/grice/blob/main/docs/RULES.md#needlessly-public-function)
  says how it treats foreign code.

grice knows the package's internal modules from `name` and
`internal_modules` in its `gleam.toml`, in the part of the compiler's
pattern syntax that
[Configuration](https://github.com/alvivi/grice/blob/main/docs/CONFIGURATION.md#module-patterns)
describes, with the limits of grice's TOML reader. Add the pack the same
way:

```gleam
grice.run(list.append(rules.default(), rules.library()))
```

The preview pack is a fourth set, of rules that find bugs real Gleam code
has and wait there for the evidence the default set asks for. Its rules
may change in any release:

- `grice_rules/constant-length-comparison`: a length compared with a
  negative number, or with 0 by `>=` or `<`, whose result is always the
  same, such as `list.length(xs) >= 0`.
- `grice_rules/random-always-zero`: `int.random(1)`, `int.random(0)` or
  `float.truncate(float.random())`, a random number that is always 0.

[How the sets change](https://github.com/alvivi/grice/blob/main/docs/RULES.md#how-the-sets-change)
says how rules move between sets. Add the pack the same way:

```gleam
grice.run(list.append(rules.default(), rules.preview()))
```

### Running your own rules

Rules are Gleam code. Write them with `grice/rule`, and run them from an
entry module of your own, such as `dev/lint.gleam`, with the built-in rules
of `grice/rules` you want beside them:

```gleam
import grice
import grice/rules
import lint/no_io_in_view

pub fn main() -> Nil {
  grice.run([no_io_in_view.rule(), ..rules.default()])
}
```

Then run that module:

```sh
gleam run -m lint -- --strict
```

Modules in `dev/` can use dev dependencies, and they aren't linted unless
`include` in `gleam.toml` selects them.

### Testing your rules

`grice/testing` runs rules over a small project built in memory, the way
`grice.run` runs them over yours. It needs no other dependency and works
with any test runner:

```gleam
import grice/testing
import my_rules/no_echo

pub fn no_echo_reports_each_echo_test() {
  testing.module("pub fn main() {\n  echo 1\n  echo 2\n}\n")
  |> testing.run([no_echo.rule()])
  |> testing.expect_codes(["my_rules/no-echo", "my_rules/no-echo"])
}

pub fn no_echo_is_silent_without_echo_test() {
  testing.module("pub fn main() {\n  1\n}\n")
  |> testing.run([no_echo.rule()])
  |> testing.expect_none
}
```

`testing.module` is a project with one module, `src/app.gleam`.
`testing.expect_codes` checks that the run shows exactly the codes given,
in order, and `testing.expect_none` that it shows none. When they don't
match, the test fails with the fixture and what grice printed for it.

[Testing rules](https://github.com/alvivi/grice/blob/main/docs/TESTING.md)
covers projects with several modules, typed rules, and the other ways to
check a run: reading its diagnostics, and snapshots of what grice prints.

### JavaScript projects

A project whose target is JavaScript runs grice as any other, on its own
target:

```sh
gleam run -m lint -- --strict
```

grice then runs on Node, with the same diagnostics, JSON and exit codes as
on Erlang. Node's stack is much smaller than Erlang's, though, so a very
large module or very deeply nested code can run grice out of stack there.

### Options

| Option | What it does |
|---|---|
| `--format human` | Diagnostics and a summary, for a person. The default. |
| `--format json` | One JSON document, for tools. See [JSON output](https://github.com/alvivi/grice/blob/main/docs/JSON.md). |
| `--format sarif` | A SARIF log, for GitHub code scanning. See [Running grice in CI](https://github.com/alvivi/grice/blob/main/docs/CI.md). |
| `--format github` | Annotations for GitHub Actions, on the files of a pull request. See [Running grice in CI](https://github.com/alvivi/grice/blob/main/docs/CI.md). |
| `--warnings-as-errors` | Fail the run when it shows a warning. Severities print unchanged. |
| `--strict` | Fail the run when its coverage has a gap: code grice couldn't parse or type. |
| `--no-color` | Don't colour the output. It's coloured only on a terminal, and never when `NO_COLOR` is set to a non-empty value. |
| `--stats` | Show how long loading and linting took, in milliseconds, and on Erlang in reductions. |
| `--list-rules` | List the rules the run checks, with their severities, without linting. |
| `--explain <code>` | Describe a rule of the run, or any built-in rule: its severity, its docs link when it has one, and for a built-in what it flags, its set and the release that added it. |
| `-h`, `--help` | Show the help. |

Each option may be given once, and in any order, but `--list-rules` and
`--explain` stand alone, with no other option but `--help`. grice takes no
paths: `include` and `exclude` in `gleam.toml` choose what it lints (see
[Configuration](https://github.com/alvivi/grice/blob/main/docs/CONFIGURATION.md)).

### Exit codes

| Code | Meaning |
|---|---|
| 0 | No error shown. |
| 1 | An error shown, or a warning or a coverage gap that `--warnings-as-errors` or `--strict` counts as one. Notes never fail a run. |
| 2 | No result: a usage error, a code `--explain` doesn't know, no `gleam.toml`, a project that couldn't be loaded, a rule set with problems, or an internal error. |

### Configuration

`[tools.grice]` in `gleam.toml` chooses the files to lint and holds
ignores, and `grice-ignore` comments hide a diagnostic in the source. grice
also reads the compiler's `name` and `internal_modules`, so rules know
which modules and types are internal. All of it is described in
[Configuration](https://github.com/alvivi/grice/blob/main/docs/CONFIGURATION.md).

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for the development workflow and the
code and commit conventions, and [`AGENTS.md`](AGENTS.md) for the design
principles and the planned architecture.

## License

grice is licensed under the [Apache License 2.0](LICENSE).
