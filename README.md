# TLA-rb

First public gem version: **0.1.0**. The result JSON schema version and design-spec version are tracked independently.

`tla-rb` checks small finite state machines written as a restricted subset of Ruby. The `ruby` engine executes the target Ruby in a child process; `tlc` translates the model and runs either the Java TLC jar or the native sTLA+ executable; `dual` runs both engines and compares their complete state graphs.

## For AI coding agents

Paste this prompt into your coding agent from the Ruby project you want to check:

```text
Read https://raw.githubusercontent.com/stockedge/TLA-rb/main/llms.txt and use TLA-rb to check the Ruby code in this project. Report the properties, states and inputs checked. Show how to reproduce any violation step by step. Ask before changing code or the scope of the check.
```

See the local [AI assistant instructions](llms.txt) for the full workflow.

## Requirements

- MRI Ruby 3.4.x or 4.1.x (CI runs tests on Ruby 4.1.0)
- Prism 1.5 or newer, before 3.0 (CI checks Prism 2.3.0 with Ruby 4.1)
- For `tlc` and `dual`, either Java 21 with a local TLA+ `tla2tools.jar`, or a local native sTLA+ executable

The checker does not download either backend. By default, set `TLA_RB_TLC_JAR` to a local jar path. To use native sTLA+, download a release from the [official sTLA+ project](https://github.com/vjeux/stlaplus) and set `TLA_RB_STLA_BIN` to its absolute executable path. An explicit sTLA+ path selects that backend for `tlc` and `dual`; it does not require Java or a TLC jar and will not fall back to TLC if the executable fails. `tla-rb doctor --format json` reports the selected backend, its version and executable, and whether Java is required.

## Quick start

```sh
bundle install
export TLA_RB_TLC_JAR=/path/to/tla2tools.jar
bundle exec exe/tla-rb doctor
bundle exec exe/tla-rb emit examples/stock-fixed.tla.json --out build/model
bundle exec exe/tla-rb check examples/stock-fixed.tla.json --engine ruby --out build/ruby
bundle exec exe/tla-rb check examples/stock-fixed.tla.json --engine dual --out build/dual --format json
bundle exec exe/tla-rb check examples/stock.tla.json --engine dual --out build/violation --format json
bundle exec exe/tla-rb replay build/violation/trace.json --config examples/stock.tla.json
```

On Linux, native sTLA+ can be selected like this:

```sh
export TLA_RB_STLA_BIN=/absolute/path/to/stla
bundle exec exe/tla-rb doctor --format json
bundle exec exe/tla-rb check examples/stock-fixed.tla.json --engine tlc --out build/stla
```

On Windows PowerShell, use an absolute path to the executable:

```powershell
$env:TLA_RB_STLA_BIN = (Resolve-Path 'C:\tools\stlaplus\stla.exe').Path
bundle exec ruby exe/tla-rb doctor --format json
bundle exec ruby exe/tla-rb check examples/stock-fixed.tla.json --engine dual --out build\dual-stla
```

The default engine is `ruby`. `tlc` does not load or execute the target Ruby. `dual` requires both engines to finish and match. When no native executable is configured, a missing TLC jar or Java runtime is an error; no engine is silently substituted.

`examples/stock-fixed.tla.json` is the passing Stock model. `examples/stock.tla.json` is intentionally faulty and should produce an invariant violation.

## Input

A JSON configuration names one Ruby class, its finite state domains, action input domains, invariants, and optional transition rules. Paths to source files are resolved relative to the JSON file. See [the passing Stock example](examples/stock-fixed.tla.json), [the intentional violation example](examples/stock.tla.json), and [the supported subset](docs/supported-subset.md).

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

Run logs, six Stock engine results, test outcomes, and implementation limits are in the [verification record](docs/verification.md). CI downloads the TLA+ v1.8.0 `tla2tools.jar` by GitHub release asset ID `975008454` and verifies its SHA-256 (`649f217632db06cd5ae2f6e4fc82a0ea0872e6471f7b6b59fe19a3e02db5abdf`) before running TLC.

## Development

```sh
bundle exec ruby -Ilib -e "require 'tla_rb'; puts TlaRb::VERSION"
bundle exec ruby -Ilib -S rake test
```

No publish or upload step is included in this repository's workflow.
