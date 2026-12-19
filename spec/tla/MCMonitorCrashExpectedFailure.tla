---- MODULE MCMonitorCrashExpectedFailure ----
EXTENDS MCMonitorCrash
\* Deliberate witness: explicit application assumption crashes m2 after DOWN;
\* m1 has no such assumption and remains running.
====
