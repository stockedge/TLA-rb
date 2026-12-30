# Regression test results

Toolchain: MRI Ruby 3.4.13, Prism 1.9.0, OpenJDK 21.0.12.1, TLC 2026.12.27.014309 (rev 52a6ba2). The TLC jar SHA-256 is `660e7b331afbf57249801377f8352d12d953c838bf94e1dedd6b4c42bc6766c8`.

Command:

```sh
bundle exec ruby test/regression_test.rb
```

Result: **22 runs, 331 assertions, 0 failures, 0 errors, 0 skips** (265.5 seconds). The regression helper used `RUBY34` to invoke Ruby 3.4 and `TLA_RB_TLC_JAR` to select the local jar.

The black-box suite runs the CLI in child processes and checks exit codes, JSON results, state and edge counts, coverage, witnesses, and trace replay. It covers G01–G06, B01–B02, R01–R03, S01–S03, S06, S09, S12, and E01–E06.

The real TLC integration task additionally passed six runs: fixed and original Stock under `ruby`, `tlc`, and `dual`. The fixed version passes with 3 states and 6 edges; the original produces a matched 2-step violation with 4 states and 8 edges. See [the verification record](verification.md).

The 100-model generated comparison suite was not run in this verification pass. The CI workflow runs it as part of `rake test`.
