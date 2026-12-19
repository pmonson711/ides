---- MODULE MCStartupStartExpectedFailure ----
EXTENDS MCStartup
\* Deliberate negative invariant: TLC must find a StartChild witness.
NoStartChild == history.action # "StartChild"
====
