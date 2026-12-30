# Dual-engine benchmark

Measured on 2026-12-30 with Ruby 3.4.13, OpenJDK 21.0.12.1, and TLC 2026.12.27.014309 (rev 52a6ba2), jar SHA-256 `660e7b331afbf57249801377f8352d12d953c838bf94e1dedd6b4c42bc6766c8`.

The end-to-end CLI benchmark measured all three engine plans on the fixed Stock and 100-state counter cases.

| Case | Engine | Elapsed | CLI working set | States | Edges | TLC raw | Result |
|---|---|---:|---:|---:|---:|---:|---|
| Fixed Stock | ruby | 6,941 ms | 43,683,840 B | 3 | 6 | — | ruby_verified |
| Fixed Stock | tlc | 8,846 ms | 44,109,824 B | 3 | 6 | 7 | model_verified |
| Fixed Stock | dual | 9,218 ms | 44,670,976 B | 3 | 6 | 7 | cross_verified, matched |
| 100-state counter | ruby | 5,173 ms | 44,810,240 B | 100 | 100 | — | ruby_verified |
| 100-state counter | tlc | 5,316 ms | 44,306,432 B | 100 | 100 | 101 | model_verified |
| 100-state counter | dual | 7,331 ms | 45,215,744 B | 100 | 100 | 101 | cross_verified, matched |

Memory is the sampled working set of the top-level CLI process. Java/TLC child memory is excluded. Full JSON is in `docs/evidence/benchmark.json`.
