# Verification record

## Stock across all engines

`rake integration` runs the original and fixed Stock examples through `ruby`, `tlc`, and `dual`. The six CLI results and replay trace are saved here:

| Input | Engine | Result | States | Edges | Evidence |
|---|---|---:|---:|---:|---|
| Fixed Stock | ruby | pass | 3 | 6 | [result](evidence/stock_fixed-ruby/result.json), [CLI JSON](evidence/stock_fixed-ruby/command.stdout.json) |
| Fixed Stock | tlc | pass | 3 | 6 | [result](evidence/stock_fixed-tlc/result.json), [CLI JSON](evidence/stock_fixed-tlc/command.stdout.json) |
| Fixed Stock | dual | matched pass | 3 | 6 | [result](evidence/stock_fixed-dual/result.json), [CLI JSON](evidence/stock_fixed-dual/command.stdout.json) |
| Original Stock | ruby | violation, Ruby replay confirmed | 4 | 8 | [result](evidence/stock_original-ruby/result.json), [trace](evidence/stock_original-ruby/trace.json) |
| Original Stock | tlc | model-confirmed violation | 4 | 8 | [result](evidence/stock_original-tlc/result.json), [trace](evidence/stock_original-tlc/trace.json) |
| Original Stock | dual | matched violation, Ruby replay confirmed | 4 | 8 | [result](evidence/stock_original-dual/result.json), [trace](evidence/stock_original-dual/trace.json) |

The fixed TLC run has 7 raw dump records and the original has 9: the initial record plus one record per labeled edge. Original Stock's shortest violation is `take(1)` followed by `take(2)`, taking `@left` from `2` to `1` to `-1`.

The retained TLC process logs and manifests include local filesystem paths. They remain local and are excluded from the evidence links above; the linked JSON results and traces use relative source references.

## Toolchain and tests

The target toolchain is MRI Ruby 3.4.13, Prism 1.9.0, Java 21.0.12.1, and TLC 2026.12.27.014309 (rev 52a6ba2), jar SHA-256 `660e7b331afbf57249801377f8352d12d953c838bf94e1dedd6b4c42bc6766c8`.

The CLI unit suite passed 3 tests and 15 assertions. The step contract suite passed 4 tests and 19 assertions for S07, S08, S10, and S11. `rake integration` passed all six cases. The black-box regression suite covers G01–G06, B01–B02, R01–R03, S01–S03, S06, S09, S12, and E01–E06. Its Ruby 3.4 rerun is recorded in [regression results](regression.md).

`rake gem_check` built the gem, installed it into a temporary local gem home, and successfully loaded `TlaRb::VERSION` from that install.

## Known differences from the requested contract

- TLC state and edge limits are checked after TLC has produced a completed graph. Exceeding either limit returns `unknown`; the current runner does not stop TLC at the exact state or edge threshold.
- Ruby target code runs in a separate process with a controlled environment. The process boundary is not an operating-system security sandbox.
- Result JSON includes `witness.status`, `witness.property`, and `counts.violations` as additional convenience fields. The required witness assurance remains in `witness.kind`, and the property category remains in `witness.property_kind`.
