---- MODULE MCStartup ----
\* The root is externally bootstrapped as Running; all five children are Idle.
\* Each child follows Idle -> Initing -> Running or InitTimedOut.
\* MaxR=1 permits one restart in a live window; a second restart attempt
\* in that same window escalates (not the first).  InitTimeout alone does not consume budget:
\* the subsequent SupervisorReacts action records the attempted restart.
VARIABLES clock, proc_state, restart_window, history

INSTANCE SupervisorModel WITH
  Processes   <- {"root", "child1", "child2", "child3", "child4", "child5"},
  Root        <- "root",
  ChildrenOf  <- [x \in {"root", "child1", "child2", "child3", "child4", "child5"} |->
                   CASE x = "root" ->
                     <<"child1", "child2", "child3", "child4", "child5">>
                   [] OTHER -> <<>>],
  Strategy    <- [x \in {"root", "child1", "child2", "child3", "child4", "child5"} |->
                   "one_for_one"],
  RestartType <- [x \in {"root", "child1", "child2", "child3", "child4", "child5"} |->
                   "permanent"],
  MaxR        <- [x \in {"root", "child1", "child2", "child3", "child4", "child5"} |->
                   CASE x = "root" -> 1 [] OTHER -> 0],
  MaxT        <- [x \in {"root", "child1", "child2", "child3", "child4", "child5"} |->
                   CASE x = "root" -> 5 [] OTHER -> 0],
  MaxClock    <- 0,
  Links       <- [p \in {"root", "child1", "child2", "child3", "child4", "child5"} |-> {}],
  Monitors    <- [p \in {"root", "child1", "child2", "child3", "child4", "child5"} |-> {}],
  TrapsExits  <- [p \in {"root", "child1", "child2", "child3", "child4", "child5"} |-> FALSE],
  CrashesOnDown <- [p \in {"root", "child1", "child2", "child3", "child4", "child5"} |-> FALSE]
====
