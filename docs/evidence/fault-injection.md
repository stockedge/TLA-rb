# Fault-injection checks

Executed on Ruby 3.4.13 with Bundler and the locally pinned TLC jar (SHA-256 `660e7b331afbf57249801377f8352d12d953c838bf94e1dedd6b4c42bc6766c8`).

`bundle exec ruby -Ilib test/fault_test.rb` completed with 11 runs, 45 assertions, and no failures, errors, or skips.

The suite mutates only generated TLA+ for label swaps, a declared state value, an invariant vector, a missing labeled operator, a before-value binding, and a missing applicable step-rule observation. Each real-TLC fault must produce a mismatch while preserving the count checks relevant to that case. A separate graph-contract test removes an applicable rule observation from both synthetic engine graphs and verifies that independent applicability validation still rejects the pair.

Boundary/infrastructure cases cover a missing jar, a timed-out TLC process, a truncated dump, and CRLF dump parsing. Replay checks reject an edited intermediate state snapshot even when later trace steps remain unchanged.
