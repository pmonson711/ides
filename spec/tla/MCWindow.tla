---- MODULE MCWindow ----
\* MaxR = 1 allows one restart in the window and escalates on a second.
\* MaxT = 1 keeps t live through clock t+1 and expires it at clock t+2.
VARIABLES clock, proc_state, restart_window, history

INSTANCE SupervisorModel WITH
  Processes   <- {"root", "child1"},
  Root        <- "root",
  ChildrenOf  <- [x \in {"root", "child1"} |->
                   CASE x = "root" -> <<"child1">> [] OTHER -> <<>>],
  Strategy    <- [x \in {"root", "child1"} |-> "one_for_one"],
  RestartType <- [x \in {"root", "child1"} |-> "permanent"],
  MaxR        <- [x \in {"root", "child1"} |->
                   CASE x = "root" -> 1 [] OTHER -> 0],
  MaxT        <- [x \in {"root", "child1"} |->
                   CASE x = "root" -> 1 [] OTHER -> 0],
  MaxClock    <- 2,
  Links       <- [p \in {"root", "child1"} |-> {}],
  Monitors    <- [p \in {"root", "child1"} |-> {}],
  TrapsExits  <- [p \in {"root", "child1"} |-> FALSE],
  CrashesOnDown <- [p \in {"root", "child1"} |-> FALSE]
ASSUME KillGraphDeep

\* history.expired is set only by a Tick that actually pruned a timestamp.
WindowExpiryWitness ==
  /\ history.action = "Tick" /\ history.expired
  /\ clock = 2 /\ restart_window["root"] = <<>>

NoWindowExpiryWitness == ~WindowExpiryWitness

\* With one prior timestamp still live, the second restart escalates.  The
\* first restart could not produce this state because MaxR = 1 permits it.
SecondRestartEscalatesWitness ==
  /\ history.action = "SupervisorReacts"
  /\ history.pid = "root" /\ history.trigger = "child1"
  /\ clock = 0 /\ restart_window["root"] = <<0>>
  /\ history.restarts = {}
  /\ proc_state["root"].state = Terminated

NoSecondRestartEscalatesWitness == ~SecondRestartEscalatesWitness
====
