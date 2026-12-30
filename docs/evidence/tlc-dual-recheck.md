# TLC and dual recheck

Environment: Ruby 3.4.13, Prism 1.9.0 through Bundler, OpenJDK 21.0.12.1, TLC 2026.12.27.014309 (rev 52a6ba2).

Command:

```powershell
$env:PATH = '<Ruby 3.4 bin directory>;' + $env:PATH
$env:TLA_RB_TLC_JAR = '<local tla2tools.jar>'
bundle exec ruby -Ilib exe/tla-rb check examples/stock-fixed.tla.json --engine dual --out ..\..\work\recheck2 --format json
```

Result was `status=pass`, `assurance=cross_verified`, `comparison=matched`, with Ruby and TLC each reporting 3 states and 6 edges. TLC's dump contained 7 raw records: the initial record plus one for each labeled edge.

The earlier mismatch in `work/recheck` came from graph representation: Ruby edges refer to states by 0-based state ID, while the TLC adapter returned state value hashes in `src` and `dst`. The comparison projected IDs through the state table, so the TLC endpoints became nil. The adapter now assigns the same 0-based IDs to its state records and uses those IDs in edge endpoints. The dual rerun above matched.
