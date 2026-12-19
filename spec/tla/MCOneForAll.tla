---- MODULE MCOneForAll ----
\* Flat one_for_all tree with two permanent workers and temporary child3.
\* A normal/shutdown exit of child3 must not stop or restart either sibling.
VARIABLES clock, proc_state, restart_window, history

INSTANCE SupervisorModel WITH
  Processes   <- {"root", "child1", "child2", "child3"},
  Root        <- "root",
  ChildrenOf  <- [x \in {"root", "child1", "child2", "child3"} |->
                   CASE x = "root" -> <<"child1", "child2", "child3">>
                   [] OTHER -> <<>>],
  Strategy    <- [x \in {"root", "child1", "child2", "child3"} |-> "one_for_all"],
  RestartType <- [x \in {"root", "child1", "child2", "child3"} |->
                   CASE x = "child3" -> "temporary" [] OTHER -> "permanent"],
  MaxR        <- [x \in {"root", "child1", "child2", "child3"} |->
                   CASE x = "root" -> 2 [] OTHER -> 0],
  MaxT        <- [x \in {"root", "child1", "child2", "child3"} |->
                   CASE x = "root" -> 2 [] OTHER -> 0],
  MaxClock    <- 0,
  Links       <- [p \in {"root", "child1", "child2", "child3"} |-> {}],
  Monitors    <- [p \in {"root", "child1", "child2", "child3"} |-> {}],
  TrapsExits  <- [p \in {"root", "child1", "child2", "child3"} |-> FALSE],
  CrashesOnDown <- [p \in {"root", "child1", "child2", "child3"} |-> FALSE]
ASSUME KillGraphDeep

TemporaryNoCascadeWitness ==
  /\ history.action = "NonRestartingExit"
  /\ history.pid = "root" /\ history.trigger = "child3"
  /\ proc_state["child1"].state = Running
  /\ proc_state["child2"].state = Running
  /\ proc_state["child3"].init_phase = Retired
  /\ proc_state["child3"].exit = Normal

NoTemporaryNoCascadeWitness == ~TemporaryNoCascadeWitness
====
