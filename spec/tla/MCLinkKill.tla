---- MODULE MCLinkKill ----
\* p1 traps exits; p2 and p3 do not.  AbnormalTermination(p3) directly kills
\* p2 but not p1.  There is deliberately no redundant LinkKill action.
VARIABLES clock, proc_state, restart_window, history

INSTANCE SupervisorModel WITH
  Processes   <- {"root", "sup", "p1", "p2", "p3"},
  Root        <- "root",
  ChildrenOf  <- [x \in {"root", "sup", "p1", "p2", "p3"} |->
                   CASE x = "root" -> <<"sup">>
                   [] x = "sup" -> <<"p1", "p2", "p3">> [] OTHER -> <<>>],
  Strategy    <- [x \in {"root", "sup", "p1", "p2", "p3"} |-> "one_for_one"],
  RestartType <- [x \in {"root", "sup", "p1", "p2", "p3"} |-> "permanent"],
  MaxR        <- [x \in {"root", "sup", "p1", "p2", "p3"} |->
                   CASE x = "sup" -> 1 [] OTHER -> 0],
  MaxT        <- [x \in {"root", "sup", "p1", "p2", "p3"} |->
                   CASE x = "sup" -> 10 [] OTHER -> 0],
  MaxClock    <- 0,
  Links       <- [x \in {"root", "sup", "p1", "p2", "p3"} |->
                   CASE x = "p1" -> {"p2", "p3"}
                   [] x = "p2" -> {"p1", "p3"}
                   [] x = "p3" -> {"p1", "p2"} [] OTHER -> {}],
  Monitors    <- [x \in {"root", "sup", "p1", "p2", "p3"} |-> {}],
  TrapsExits  <- [x \in {"root", "sup", "p1", "p2", "p3"} |->
                   CASE x = "p1" -> TRUE [] OTHER -> FALSE],
  CrashesOnDown <- [x \in {"root", "sup", "p1", "p2", "p3"} |-> FALSE]
ASSUME KillGraphDeep

DirectLinkWitness ==
  /\ history.action = "AbnormalTermination" /\ history.pid = "p3"
  /\ history.victims = {"p2"}
  /\ proc_state["p2"].state = Terminated
  /\ proc_state["p2"].exit = Abnormal
  /\ proc_state["p1"].state = Running

NoDirectLinkWitness == ~DirectLinkWitness
====
