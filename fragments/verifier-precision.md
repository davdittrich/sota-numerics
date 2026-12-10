Report each item below as a finding; this capability declares no gate at execute:wave:post.
Confirm the mechanism the plan justified in its Alternatives Considered section is the mechanism that actually shipped — flag a divergence even if the code works.
Flag silent scope or precision reductions: a formula quietly simplified, an edge case quietly dropped, a stable algorithm quietly swapped for an unstable shortcut, a test tolerance loosened or an expected value rewritten with no reason why the old one was wrong.
Flag hardcoded constants standing in for a value that should be derived or measured, a speed or overhead claim that no measurement over 3 or more runs per side backs, and a precision claim that no measurement or cited source backs.
Flag an unreachable or unwritten branch, and an argument whose accepted values are undocumented at its definition, or a solver status left unchecked.
Flag agent-invoked code that is not quiet: progress chatter on the success path, a diagnosis that does not name its fix, or an unbounded dump where a file path belongs.
Flag prose that is not legible: a comment restating what the code already says, a completion criterion with no checkable bound, or a simplification whose ceiling is unnamed.
Flag code that does not go with the grain of the project: a new naming scheme where one already exists, an error shape that differs from the module's neighbours, or a test placed outside where this project's tests live.
