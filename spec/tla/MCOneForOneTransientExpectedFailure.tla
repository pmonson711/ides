---- MODULE MCOneForOneTransientExpectedFailure ----
EXTENDS MCOneForOne
\* TLC must retire a transient child after shutdown without touching child1.
====
