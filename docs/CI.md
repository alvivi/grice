# Running grice in CI

grice exits with the same codes whatever it prints, so a CI step can fail
on them in any format. Two formats are made for GitHub: `--format github`
writes annotations, which GitHub Actions shows on the files of a pull
request, and `--format sarif` writes a SARIF 2.1.0 log for GitHub code
scanning, which shows each finding as an alert on the lines it's about.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | No error shown. Warnings and notes pass by default, the coverage notes about code grice couldn't type included. |
| 1 | An error shown, such as a module that doesn't parse, or a warning or a coverage gap that `--warnings-as-errors` or `--strict` counts as one. `--strict` fails a run with any gap. |
| 2 | No result: a usage error, no `gleam.toml`, a project that couldn't be loaded, a rule set with problems, or an internal error. |

A run without a result still prints its format's document, saying why. A
usage error is the exception: it goes to standard error as text, since the
format may be what's wrong.

## Annotations in GitHub Actions

```yaml
      - name: Run grice
        run: gleam run -m grice -- --format github
```

`--format github` prints a workflow command per diagnostic, which the
runner turns into an annotation on the files of a pull request, then what
the human output ends with: the counts, the coverage and, when they apply,
the sentence that says which option failed the run and the `--stats` block.

- An error, a warning or a note is an `error`, `warning` or `notice`
  annotation. Its title is the code and the title, and its message the
  label, the explanation, the hint and the rule's docs link. It marks the
  span's lines, with the first column, in codepoints, when that's one line.
  A diagnostic with no location, as a run without a result has, annotates
  no file.
- Paths are absolute, and the runner makes those under `github.workspace`
  relative to it, so they name the right files from a subdirectory or a
  step's own `working-directory`.
- The runner annotates ten commands of each type in a step, and logs every
  message, cut at 4,096 characters. grice writes them all, and the summary
  counts them all.

## Code scanning with SARIF

This workflow writes the log and uploads it to code scanning. `gleam run`
prints its own messages on standard error, so the file holds the log alone.

```yaml
name: grice

on:
  push:
    branches: [main]
  pull_request:

jobs:
  code-scanning:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      security-events: write
    steps:
      - uses: actions/checkout@v5
      - uses: erlef/setup-beam@v1
        with:
          otp-version: "28"
          gleam-version: "1.19.2"
      - name: Run grice
        shell: bash
        run: |
          status=0
          gleam run -m grice -- --format sarif > grice.sarif \
            || status=$?
          if [ "$status" -gt 1 ] || ! jq -es 'length == 1 and
              (.[0].runs[0].invocations[0].executionSuccessful
                == true)' grice.sarif > /dev/null; then
            echo "grice's run was incomplete or had no result."
            exit 1
          fi
      - uses: github/codeql-action/upload-sarif@v4
        with:
          sarif_file: grice.sarif
          category: grice
      - uses: actions/upload-artifact@v7
        if: failure()
        with:
          name: grice-sarif
          path: grice.sarif
```

The step lets findings through: exit code 1 means grice showed an error,
or a warning `--warnings-as-errors` counts, which the upload puts into code
scanning. It fails with a fixed line when the run had no result, when it
wasn't complete, or when the file isn't one JSON document whose first
invocation has `executionSuccessful` set to `true`. A run isn't complete
when its coverage has a gap, even one that exits with 0, or when a rule
made a report grice couldn't show. The check reads no more of the log,
which grice writes with one run and one invocation.

The upload comes only after that check, since GitHub takes each upload as
a replacement for the category's earlier results, and an incomplete log
would close alerts for code grice didn't see. When the step fails, the log
is kept as an artifact instead, where its notifications say what went
wrong. The step prints none of the log's text: a diagnostic can hold paths
from the repository, and the runner reads a workflow command anywhere in a
line a step prints, which is why `--format github` escapes every value.

What the workflow needs:

- `contents: read` and `security-events: write`, and in a private
  repository `actions: read` too.
- GitHub Code Security enabled, for a private or internal repository.
- Bash and jq, which GitHub's hosted runners have.

For a project in a subdirectory of the repository, say `app`, give the
step `working-directory: app`, and use `app/grice.sarif` for the upload's
`sarif_file` and the artifact's `path`, which are read from the workspace,
not from where the step runs. The log's paths are absolute, and the upload
makes them relative to the checkout, so they name the right files. A
repository checked out somewhere other than the workspace needs the
upload's `checkout_path` set to where it is.

### What the log holds

- One run. Its `tool.driver.rules` describes each rule of the run, then
  each of grice's own codes among the results. A rule's docs link is always
  in `help`, and in `helpUri` too when it's a lowercase `http` or `https`
  URL whose host has ASCII letters, digits, dots and hyphens, with an
  optional numeric port, then an optional path and fragment of unreserved
  characters and percent escapes, `/` separating the path's segments, and
  no query or user info, such as `https://example.com/lint#no-io`.
- A result for each diagnostic with a location that isn't a coverage gap's:
  a rule's finding, or a warning about a suppression comment. Its message is
  what's wrong at that place, then the explanation and the hint.
- A notification for every other diagnostic, in the run's one invocation:
  each coverage gap, with its location when it has one, and each diagnostic
  with no location, such as an unused ignore. GitHub shows neither these
  nor `executionSuccessful`, which is why the step checks it.
- Paths as absolute `file://` URIs. A file reached through a symbolic link
  inside the project is named by its path in the project, while GitHub asks
  for paths with links resolved.
- Columns counted in Unicode codepoints, as `columnKind` says, where a byte
  order mark at the start of a file doesn't count.
- A finding's secondary labels as related locations, which GitHub doesn't
  link to.
- With `--stats`, what the JSON's `stats` holds, in the invocation's
  `properties`.

A run without a result writes no rules, its diagnostics as error
notifications, and no `results`, which SARIF reads as analysis that didn't
happen. That includes the rare run whose results grice couldn't render, a
bug in grice, whose log is a fallback that reports it. GitHub may refuse
such a log, which the step never uploads.

## The library

`grice.render` gives a tool of your own what the command line prints,
without `--stats`: `grice.Github` the annotations, without the sentence an
option that fails the run adds, and `grice.Sarif` the log. For the log, the
root must hold no `..`, which a file URI can't and which grice doesn't
resolve: with one, the log isn't valid SARIF. The command line's root never
holds one.
