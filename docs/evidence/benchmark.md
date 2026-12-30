# Dual-engine benchmark

Measured on 2026-12-30 with Ruby 3.4.13, OpenJDK 21.0.12.1, and TLC 2026.12.27.014309 (rev 52a6ba2), jar SHA-256 `660e7b331afbf57249801377f8352d12d953c838bf94e1dedd6b4c42bc6766c8`.

The end-to-end CLI benchmark measured all three engine plans on the fixed Stock and 100-state counter cases.

| Case | Engine | Elapsed | CLI working set | States | Edges | TLC raw | Result |
|---|---|---:|---:|---:|---:|---:|---|
| Fixed Stock | ruby | 11,222 ms | 43,851,776 B | 3 | 6 | — | ruby_verified |
| Fixed Stock | tlc | 15,888 ms | 44,204,032 B | 3 | 6 | 7 | model_verified |
| Fixed Stock | dual | 17,376 ms | 44,756,992 B | 3 | 6 | 7 | cross_verified, matched |
| 100-state counter | ruby | 11,464 ms | 44,027,904 B | 100 | 100 | — | ruby_verified |
| 100-state counter | tlc | 18,924 ms | 44,433,408 B | 100 | 100 | 101 | model_verified |
| 100-state counter | dual | 17,857 ms | 44,789,760 B | 100 | 100 | 101 | cross_verified, matched |

Memory is the sampled working set of the top-level CLI process. Java/TLC child memory is excluded. Full JSON is in `docs/evidence/benchmark.json`.
