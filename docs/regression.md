# Regression test results

Run date: 2026-12-30 (UTC)  
Runtime: Ruby 4.0.10, Prism 1.8.2  
Java: Temurin 21.0.12.1  
TLC jar: `work/tla2tools.jar`  
TLC jar SHA-256: `660E7B331AFBF57249801377F8352D12D953C838BF94E1DEDD6B4C42BC6766C8`

Command, run from `outputs/tla-rb`:

```sh
ruby test/regression_test.rb
```

Result: **22 runs, 331 assertions, 0 failures, 0 errors, 0 skips** (106.9 seconds).

The black-box suite invokes `exe/tla-rb` in separate processes and reads JSON output plus the generated trace artifact. It covers G01–G06, B01–B02, R01–R03, S01–S03, S06, S09, S12, and E01–E06. TLC and dual cases used the local jar above; missing-jar cases used a temporary nonexistent path.

The run exercised both engines for the TLC and dual cases. It did not run the 100-model generated comparison suite, the complete integration suite, or a Ruby 3.4 runtime. The environment used Ruby 4.0.10; the regression helper uses `RUBY34` when set and otherwise selects the current Ruby executable.

The fixtures encode finite domains and expected reachable graph sizes directly. In particular, the stock input restricted to `take(1)` still reaches `2`, `1`, and `0`; the nested sequential update has 3 states and 6 edges; and the delayed invariant violation uses three input labels with a guarded one-unit update so the graph closes within its declared domain and the shortest counterexample has 3 steps.
