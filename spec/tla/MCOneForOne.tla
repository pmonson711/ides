---- MODULE MCOneForOne ----
\* Flat one_for_one tree: permanent child1 and transient child2.
\* Normal and shutdown exits of child2 are retired without restarting child1.
VARIABLES clock, proc_state, restart_window, history

INSTANCE SupervisorModel WITH
  Processes   <- {"root", "child1", "child2"},
  Root        <- "root",
  ChildrenOf  <- [x \in {"root", "child1", "child2"} |->
                   CASE x = "root" -> <<"child1", "child2">> [] OTHER -> <<>>],
  Strategy    <- [x \in {"root", "child1", "child2"} |-> "one_for_one"],
  RestartType <- [x \in {"root", "child1", "child2"} |->
                   CASE x = "child2" -> "transient" [] OTHER -> "permanent"],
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

TransientShutdownNoCascadeWitness ==
  /\ history.action = "NonRestartingExit"
  /\ history.pid = "root" /\ history.trigger = "child2"
  /\ proc_state["child1"].state = Running
  /\ proc_state["child2"].init_phase = Retired
  /\ proc_state["child2"].exit = Shutdown

NoTransientShutdownNoCascadeWitness == ~TransientShutdownNoCascadeWitness
====
