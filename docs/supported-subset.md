# Supported Ruby subset

The initial checker accepts one top-level class with no inheritance, executable top-level statements, or duplicate definitions. `initialize` takes no arguments and assigns each declared instance variable exactly once to a Boolean or bounded integer literal.

Actions use required positional parameters only. Action bodies allow instance-variable assignments and `if` / `else` statements. Expressions allow Boolean and integer literals, local and instance-variable references, integer `+` and `-`, equality and integer ordering, `!`, `&&`, and `||`. Boolean operators preserve short-circuit evaluation. Action return values are not observed.

State and input domains are finite arrays of one type. Integers and every intermediate arithmetic result must remain in `-1_000_000..1_000_000`. The state domains detect out-of-domain transitions; they do not clamp or remove them. Each action/input tuple is a transition label, including transitions that leave state unchanged.

An invariant is a no-argument pure Boolean method. A step rule is associated with one action; it receives selected prior state values followed by all action arguments and observes the post-state in its body. Unsupported syntax is reported with a source location rather than approximated.

Strings, `nil`, collections, loops, blocks, explicit returns, local-variable assignment, calls to external methods, dynamic dispatch, metaprogramming, and exception handling are outside this version's input contract.
