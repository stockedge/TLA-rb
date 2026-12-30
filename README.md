# tla-rb

First public gem version: **0.1.0**. The result JSON schema version and design-spec version are tracked independently.

`tla-rb` checks small finite state machines written as a restricted subset of Ruby. The `ruby` engine executes the target Ruby in a child process; `tlc` translates the model and runs the TLC jar configured by `TLA_RB_TLC_JAR`; `dual` runs both and compares their complete state graphs.

## Requirements

- MRI Ruby 3.4.x
- Prism 1.5 or newer in the 1.x series
- Java 21 and a locally supplied TLA+ `tla2tools.jar` for `tlc` and `dual`

The checker does not download TLC. Set `TLA_RB_TLC_JAR` to the local jar path. `tla-rb doctor --format json` reports detected versions and the jar SHA-256.

## Quick start

```sh
bundle install
export TLA_RB_TLC_JAR=/path/to/tla2tools.jar
bundle exec exe/tla-rb doctor
bundle exec exe/tla-rb emit examples/stock/stock.tla.json --out build/model
bundle exec exe/tla-rb check examples/stock/stock.tla.json --engine ruby --out build/ruby
bundle exec exe/tla-rb check examples/stock/stock.tla.json --engine dual --out build/dual --format json
bundle exec exe/tla-rb replay build/dual/trace.json --config examples/stock/stock.tla.json
```

The default engine is `ruby`. `tlc` does not load or execute the target Ruby. `dual` requires both engines to finish and match. A missing TLC jar is an error; no engine is silently substituted.

## Input

A JSON configuration names one Ruby class, its finite state domains, action input domains, invariants, and optional transition rules. Paths to source files are resolved relative to the JSON file. See [the Stock example](examples/stock/stock.tla.json) and [the supported subset](docs/supported-subset.md).

```json
{
  "version": 1,
  "source": "stock.rb",
  "class": "Stock",
  "state": {"@left": [-1, 0, 1, 2]},
  "actions": {"take": {"n": [1, 2]}},
  "invariants": ["nonnegative?"],
  "step_rules": []
}
```

Check exit codes are `0` pass, `1` verified violation, `2` invalid input, `3` unsupported input, `4` unknown/incomplete, `5` mismatch, and `6` execution error. Only exit code 0 is successful for CI. Results use schema version 3 and are saved as `result.json`; graph logs and counterexample artifacts are placed in the selected output directory.

`--out` must name a new or empty directory. When omitted, a unique temporary output directory is used. Resource limits are configurable with `--timeout`, `--max-states`, `--max-edges`, and `--max-labels`.

## Verification

Run logs, six Stock engine results, test outcomes, and implementation limits are in the [verification record](docs/verification.md). It records spec gaps and the local TLC jar checksum.

## Development

```sh
bundle exec ruby -Ilib -e "require 'tla_rb'; puts TlaRb::VERSION"
bundle exec ruby -Ilib -S rake test
```

No publish or upload step is included in this repository's workflow.
