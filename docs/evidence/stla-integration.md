# sTLA+ integration evidence

The opt-in backend uses the official sTLA+ command shape `stla tlc ...`. The
project README describes sTLA+ as a native, Java-free replacement for TLC and
shows `./stla tlc MySpec`; its TLC command accepts TLC's options, including
`-workers`, `-config`, and `-dump`:
[official sTLA+ README](https://github.com/vjeux/stlaplus#use).

The runner selects this backend only when `TLA_RB_STLA_BIN` names an absolute
path. It runs `stla tlc -workers 1 -dump <absolute-path> -config <cfg> <spec>`.
The same state-dump text format is emitted as the TLC jar for the translated
model, so the existing strict `DumpReader` and record-count completeness check
remain in force. A selected sTLA+ binary failure is returned as an error and
does not fall back to the Java backend.

## Observed run

- Binary: sTLA+ Release 1.30.0, Windows x86-64, `stla.exe`.
- Invocation: `TLA_RB_STLA_BIN=<absolute stla.exe>`, no TLC jar configured,
  Java executable deliberately set to a missing command.
- Model: regression Stock fixture (`stock_original.json`).
- Result: complete; 4 projected states, 8 labeled edges, 9 raw TLC dump records.
- The real-binary check was run by `script/stla_integration.rb`; the test suite
  keeps this platform-dependent invocation in the script rather than
  implicitly finding a local binary.
- Unit test: `test/tlc_test.rb` verifies invalid absolute and relative paths
  fail without fallback.
