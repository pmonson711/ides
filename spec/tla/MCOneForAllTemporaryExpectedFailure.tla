---- MODULE MCOneForAllTemporaryExpectedFailure ----
EXTENDS MCOneForAll
\* TLC must reach correct retirement of a temporary child while both siblings
\* remain Running.  A cascade would make this exact witness unreachable.
====
