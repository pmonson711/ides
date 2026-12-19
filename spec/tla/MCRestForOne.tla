---- MODULE MCRestForOne ----
\* Ordered rest_for_one children.  Trigger i affects exactly i..N.
VARIABLES clock, proc_state, restart_window, history

INSTANCE SupervisorModel WITH
  Processes   <- {"root", "child1", "child2", "child3"},
  Root        <- "root",
  ChildrenOf  <- [x \in {"root", "child1", "child2", "child3"} |->
                   CASE x = "root" -> <<"child1", "child2", "child3">>
                   [] OTHER -> <<>>],
  Strategy    <- [x \in {"root", "child1", "child2", "child3"} |-> "rest_for_one"],
  RestartType <- [x \in {"root", "child1", "child2", "child3"} |-> "permanent"],
  MaxR        <- [x \in {"root", "child1", "child2", "child3"} |->
                   CASE x = "root" -> 3 [] OTHER -> 0],
  MaxT        <- [x \in {"root", "child1", "child2", "child3"} |->
                   CASE x = "root" -> 2 [] OTHER -> 0],
  MaxClock    <- 0,
  Links       <- [p \in {"root", "child1", "child2", "child3"} |-> {}],
  Monitors    <- [p \in {"root", "child1", "child2", "child3"} |-> {}],
  TrapsExits  <- [p \in {"root", "child1", "child2", "child3"} |-> FALSE],
  CrashesOnDown <- [p \in {"root", "child1", "child2", "child3"} |-> FALSE]
ASSUME KillGraphDeep

FirstPositionWitness ==
  /\ history.action = "SupervisorReacts"
  /\ history.pid = "root" /\ history.trigger = "child1"
  /\ history.restarts = {"child1", "child2", "child3"}
  /\ \A p \in {"child1", "child2", "child3"} :
       proc_state[p].init_phase = Initing

MiddlePositionWitness ==
  /\ history.action = "SupervisorReacts"
  /\ history.pid = "root" /\ history.trigger = "child2"
  /\ history.restarts = {"child2", "child3"}
  /\ proc_state["child1"].state = Running
  /\ proc_state["child2"].init_phase = Initing
  /\ proc_state["child3"].init_phase = Initing

LastPositionWitness ==
  /\ history.action = "SupervisorReacts"
  /\ history.pid = "root" /\ history.trigger = "child3"
  /\ history.restarts = {"child3"}
  /\ proc_state["child1"].state = Running
  /\ proc_state["child2"].state = Running
  /\ proc_state["child3"].init_phase = Initing

NoFirstPositionWitness == ~FirstPositionWitness
NoMiddlePositionWitness == ~MiddlePositionWitness
NoLastPositionWitness == ~LastPositionWitness
====
