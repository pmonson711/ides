---- MODULE MCNestedDeep4 ----
\* root -> supA (rest_for_one) -> supB (one_for_all) -> supC (one_for_one)
\* -> worker1, worker2.  Exhaustive checking covers nested stop/restart and
\* escalation paths; no particular failure trace is assumed to occur.
VARIABLES clock, proc_state, restart_window, history

INSTANCE SupervisorModel WITH
  Processes   <- {"root", "supA", "supB", "supC", "worker1", "worker2"},
  Root        <- "root",
  ChildrenOf  <- [x \in {"root", "supA", "supB", "supC", "worker1", "worker2"} |->
                   CASE x = "root" -> <<"supA">>
                   [] x = "supA" -> <<"supB">>
                   [] x = "supB" -> <<"supC">>
                   [] x = "supC" -> <<"worker1", "worker2">>
                   [] OTHER -> <<>>],
  Strategy    <- [x \in {"root", "supA", "supB", "supC", "worker1", "worker2"} |->
                   CASE x = "supA" -> "rest_for_one"
                   [] x = "supB" -> "one_for_all"
                   [] x = "supC" -> "one_for_one"
                   [] OTHER -> "one_for_one"],
  RestartType <- [x \in {"root", "supA", "supB", "supC", "worker1", "worker2"} |->
                   "permanent"],
  MaxR        <- [x \in {"root", "supA", "supB", "supC", "worker1", "worker2"} |->
                   CASE x = "root" -> 1 [] x = "supA" -> 1
                   [] x = "supB" -> 1 [] x = "supC" -> 1 [] OTHER -> 0],
  MaxT        <- [x \in {"root", "supA", "supB", "supC", "worker1", "worker2"} |->
                   CASE x = "root" -> 5 [] x = "supA" -> 3
                   [] x = "supB" -> 3 [] x = "supC" -> 3 [] OTHER -> 0],
  MaxClock    <- 0,
  Links       <- [p \in {"root", "supA", "supB", "supC", "worker1", "worker2"} |-> {}],
  Monitors    <- [p \in {"root", "supA", "supB", "supC", "worker1", "worker2"} |-> {}],
  TrapsExits  <- [p \in {"root", "supA", "supB", "supC", "worker1", "worker2"} |-> FALSE],
  CrashesOnDown <- [p \in {"root", "supA", "supB", "supC", "worker1", "worker2"} |-> FALSE]
ASSUME KillGraphDeep
====
