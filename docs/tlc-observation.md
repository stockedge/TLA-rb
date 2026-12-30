# TLC execution and dump observation

The TLC adapter uses an explicitly supplied jar. It does not download a jar during a check.

## Local pinned artifact

- Source: <https://github.com/tlaplus/tlaplus/releases/download/v1.8.0/tla2tools.jar>
- File: `work/tla2tools.jar` (kept outside the gem source tree)
- SHA-256: `660E7B331AFBF57249801377F8352D12D953C838BF94E1DEDD6B4C42BC6766C8`
- TLC reports: `TLC2 Version 2026.12.27.014309 (rev: 52a6ba2)`
- Runtime: OpenJDK 21.0.12.1, Windows x64

The release URL is an upstream release asset. Because an upstream issue documented mutation of the v1.8.0 artifact, always verify the recorded hash before using it. A hash mismatch is a different tool artifact and must not be accepted as this pinned test environment.

## Observed hand-written model

Ran the two-state model from the agent instructions with:

```sh
java -cp "$TLA_RB_TLC_JAR" tlc2.TLC -workers 1 -dump reached.dump -config Model.cfg Model.tla
```

Observed completion marker: `Model checking completed. No error has been found.`

TLC reported 5 distinct states in the dump. The file contained 5 complete records, numbered 1 through 5. Record 1 had `tag = 0`; the other four represented the two labels from each of the two source states. The dump included each requested variable (`s`, `src`, `tag`, `bad`, `ok`) in every record. This confirmed that the format can preserve self-edges and multiple labeled edges even when projected destination values repeat.

The adapter also ran the emitted Stock model on the same jar: the original version produced 4 projected values, 8 labeled edges, 9 raw dump records, and one invariant violation. TLC output used the standard `State N:` header followed by one `/\\ name = value` line per variable, with a blank line between records.

## Adapter completeness checks

The runner accepts a completed run only when the process exits successfully, the no-error completion marker is present, every dump record contains every expected variable exactly once, all values are in the supported Boolean/integer/tuple syntax, there is exactly one `tag = 0` record, and the dump record count matches TLC's reported distinct-state count. Unknown variables, missing fields, duplicate fields, unknown labels, bad boundary flags, malformed tuple values, and count mismatches are errors. The dump reader does not synthesize omitted observations from Ruby-side values.
