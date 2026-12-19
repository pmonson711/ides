---- MODULE MCMonitorCrash ----
\* m1 monitors m2; m2 monitors m3.  Ordinary DOWN delivery is nonfatal.
\* The scenario explicitly assumes m2's application code crashes on DOWN
\* (CrashesOnDown[m2]=TRUE), while m1's code does not.  m3's death can
\* make m2 crash, but m1 survives.  This is not an OTP monitor guarantee.
VARIABLES clock, proc_state, restart_window, history

INSTANCE SupervisorModel WITH
  Processes   <- {"root", "sup", "m1", "m2", "m3"},
  Root        <- "root",
  ChildrenOf  <- [x \in {"root", "sup", "m1", "m2", "m3"} |->
                   CASE x = "root" -> <<"sup">>
                   [] x = "sup" -> <<"m1", "m2", "m3">> [] OTHER -> <<>>],
  Strategy    <- [x \in {"root", "sup", "m1", "m2", "m3"} |-> "one_for_one"],
  RestartType <- [x \in {"root", "sup", "m1", "m2", "m3"} |-> "permanent"],
  MaxR        <- [x \in {"root", "sup", "m1", "m2", "m3"} |->
                   CASE x = "sup" -> 1 [] OTHER -> 0],
  MaxT        <- [x \in {"root", "sup", "m1", "m2", "m3"} |->
                   CASE x = "sup" -> 10 [] OTHER -> 0],
  MaxClock    <- 0,
  Links       <- [x \in {"root", "sup", "m1", "m2", "m3"} |-> {}],
  Monitors    <- [x \in {"root", "sup", "m1", "m2", "m3"} |->
                   CASE x = "m1" -> {"m2"} [] x = "m2" -> {"m3"}
                   [] OTHER -> {}],
  TrapsExits  <- [x \in {"root", "sup", "m1", "m2", "m3"} |-> FALSE],
  CrashesOnDown <- [x \in {"root", "sup", "m1", "m2", "m3"} |->
                     CASE x = "m2" -> TRUE [] OTHER -> FALSE]
ASSUME KillGraphDeep

ApplicationDownCrashWitness ==
  /\ history.action = "MonitorCrash" /\ history.pid = "m3"
  /\ history.victims = {"m2"}
  /\ proc_state["m2"].state = Terminated
  /\ proc_state["m2"].exit = Abnormal
  /\ proc_state["m1"].state = Running

NoApplicationDownCrashWitness == ~ApplicationDownCrashWitness
====
