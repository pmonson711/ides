---- MODULE MCNestedDeep3 ----
\* root -> supA (one_for_all) -> supB (rest_for_one) and worker3.
\* supB -> worker1, worker2.  Triggering worker1 affects both supB children;
\* triggering worker2 affects only worker2.  MaxR counts each child restart.
VARIABLES clock, proc_state, restart_window, history

INSTANCE SupervisorModel WITH
  Processes   <- {"root", "supA", "supB", "worker1", "worker2", "worker3"},
  Root        <- "root",
  ChildrenOf  <- [x \in {"root", "supA", "supB", "worker1", "worker2", "worker3"} |->
                   CASE x = "root" -> <<"supA">>
                   [] x = "supA" -> <<"supB", "worker3">>
                   [] x = "supB" -> <<"worker1", "worker2">>
                   [] OTHER -> <<>>],
  Strategy    <- [x \in {"root", "supA", "supB", "worker1", "worker2", "worker3"} |->
                   CASE x = "supA" -> "one_for_all"
                   [] x = "supB" -> "rest_for_one"
                   [] OTHER -> "one_for_one"],
  RestartType <- [x \in {"root", "supA", "supB", "worker1", "worker2", "worker3"} |->
                   "permanent"],
  MaxR        <- [x \in {"root", "supA", "supB", "worker1", "worker2", "worker3"} |->
                   CASE x = "root" -> 1 [] x = "supA" -> 1
                   [] x = "supB" -> 1 [] OTHER -> 0],
  MaxT        <- [x \in {"root", "supA", "supB", "worker1", "worker2", "worker3"} |->
                   CASE x = "root" -> 5 [] x = "supA" -> 3
                   [] x = "supB" -> 3 [] OTHER -> 0],
  MaxClock    <- 0,
  Links       <- [p \in {"root", "supA", "supB", "worker1", "worker2", "worker3"} |-> {}],
  Monitors    <- [p \in {"root", "supA", "supB", "worker1", "worker2", "worker3"} |-> {}],
  TrapsExits  <- [p \in {"root", "supA", "supB", "worker1", "worker2", "worker3"} |-> FALSE],
  CrashesOnDown <- [p \in {"root", "supA", "supB", "worker1", "worker2", "worker3"} |-> FALSE]
ASSUME KillGraphDeep
====
