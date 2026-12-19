---- MODULE MCSimpleOneForOne ----
\* Static finite approximation of simple_one_for_one with two permanent workers.
VARIABLES clock, proc_state, restart_window, history

INSTANCE SupervisorModel WITH
  Processes   <- {"root", "child1", "child2"},
  Root        <- "root",
  ChildrenOf  <- [x \in {"root", "child1", "child2"} |->
                   CASE x = "root" -> <<"child1", "child2">> [] OTHER -> <<>>],
  Strategy    <- [x \in {"root", "child1", "child2"} |-> "simple_one_for_one"],
  RestartType <- [x \in {"root", "child1", "child2"} |-> "permanent"],
  MaxR        <- [x \in {"root", "child1", "child2"} |->
                   CASE x = "root" -> 1 [] OTHER -> 0],
  MaxT        <- [x \in {"root", "child1", "child2"} |->
                   CASE x = "root" -> 2 [] OTHER -> 0],
  MaxClock    <- 0,
  Links       <- [p \in {"root", "child1", "child2"} |-> {}],
  Monitors    <- [p \in {"root", "child1", "child2"} |-> {}],
  TrapsExits  <- [p \in {"root", "child1", "child2"} |-> FALSE],
  CrashesOnDown <- [p \in {"root", "child1", "child2"} |-> FALSE]
ASSUME KillGraphDeep
====
