---- MODULE MCStartupTimeoutExpectedFailure ----
EXTENDS MCStartup
\* Deliberate negative invariant: the trace necessarily contains StartChild
\* followed by InitTimeout for the same initially Idle child.
NoInitTimeout == history.action # "InitTimeout"
====
