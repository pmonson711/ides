---- MODULE SupervisorTree ----
EXTENDS Naturals, Sequences, FiniteSets, TLC

(*
  Static tree, policy, and pure derived operators for SupervisorModel.

  Restart timestamps use OTP's inclusive-threshold sliding window. A restart
  recorded at t is live at clock c exactly when c =< t + MaxT[sup]. Thus with
  MaxT = 1 and discrete ticks, a restart at t expires at t + 2. Len, rather than
  a set of timestamps, counts restarts because several restarts may share one.

  Monitors are not inherently fatal in Erlang/OTP.  CrashesOnDown[p] is an
  explicit application-specific assumption that p's code terminates p after
  receiving a monitored process's DOWN message.
*)

Running    == "running"
Terminated == "terminated"

OneForOne       == "one_for_one"
OneForAll       == "one_for_all"
RestForOne      == "rest_for_one"
SimpleOneForOne == "simple_one_for_one"
Strategies == {OneForOne, OneForAll, RestForOne, SimpleOneForOne}

Permanent == "permanent"
Transient == "transient"
Temporary == "temporary"
RestartTypes == {Permanent, Transient, Temporary}

Normal   == "normal"
Shutdown == "shutdown"
Abnormal == "abnormal"
ExitReasons == {Normal, Shutdown, Abnormal}

SupervisorType == "supervisor"
WorkerType     == "worker"
ProcTypes == {SupervisorType, WorkerType}

(* Idle means initial init has not started (or a canceled init may be retried).
   Initing means init is currently executing.  Running means init completed;
   the independent process state may subsequently become Terminated.
   InitTimedOut records a failed init.  Retired records a handled exit for
   which the restart policy does not restart the child. *)
Idle         == "idle"
Initing      == "initing"
InitTimedOut == "init_timed_out"
Retired      == "retired"
InitPhases == {Idle, Initing, Running, InitTimedOut, Retired}

CONSTANTS Processes, Root, ChildrenOf, Strategy, RestartType,
          MaxR, MaxT, MaxClock, Links, Monitors, TrapsExits, CrashesOnDown

ASSUME Root \in Processes
ASSUME ChildrenOf \in [Processes -> Seq(Processes)]
ASSUME Strategy \in [Processes -> Strategies]
ASSUME RestartType \in [Processes -> RestartTypes]
ASSUME MaxR \in [Processes -> Nat]
ASSUME MaxT \in [Processes -> Nat]
ASSUME MaxClock \in Nat
ASSUME Links \in [Processes -> SUBSET Processes]
ASSUME Monitors \in [Processes -> SUBSET Processes]
ASSUME TrapsExits \in [Processes -> BOOLEAN]
ASSUME CrashesOnDown \in [Processes -> BOOLEAN]
ASSUME \A p, q \in Processes : q \in Links[p] <=> p \in Links[q]

SeqToSet(seq) == {seq[i] : i \in 1..Len(seq)}

PositionOf(elem, seq) == CHOOSE i \in 1..Len(seq) : seq[i] = elem

IsSupervisor(p) == ChildrenOf[p] # <<>>
IsWorker(p) == ChildrenOf[p] = <<>>

ParentOf(p) ==
  IF p = Root THEN Root
  ELSE CHOOSE sup \in Processes : p \in SeqToSet(ChildrenOf[sup])

AncestorsOf(p) ==
  LET Anc[pp \in Processes, acc \in SUBSET Processes] ==
        IF pp = Root THEN acc
        ELSE LET parent == ParentOf(pp)
             IN Anc[parent, acc \cup {parent}]
  IN Anc[p, {}]

DescendantsOf(p) ==
  LET Desc[frontier \in SUBSET Processes, acc \in SUBSET Processes] ==
        IF frontier = {} THEN acc
        ELSE LET next == UNION {SeqToSet(ChildrenOf[q]) : q \in frontier}
             IN Desc[next \ acc, acc \cup next]
  IN Desc[{p}, {p}] \ {p}

Subtree(p) == {p} \cup DescendantsOf(p)

SiblingsOf(p) == SeqToSet(ChildrenOf[ParentOf(p)]) \ {p}

MyPosition(p) ==
  IF p = Root THEN 0 ELSE PositionOf(p, ChildrenOf[ParentOf(p)])

LinkKillersOf(p) ==
  IF TrapsExits[p] THEN {} ELSE Links[p] \ {p}

(* This is an application-code kill edge, not an OTP monitor guarantee. *)
MonitorKillersOf(p) ==
  IF CrashesOnDown[p] THEN Monitors[p] ELSE {}

KillGraph(P) ==
  LET sup       == ParentOf(P)
      strat     == Strategy[sup]
      ancestors == AncestorsOf(P)
      siblings  == SiblingsOf(P)
      pos       == MyPosition(P)
      restartableSiblings == {s \in siblings : RestartType[s] # Temporary}
      killerSiblings ==
        CASE strat = OneForAll -> restartableSiblings
          [] strat = RestForOne ->
               restartableSiblings \intersect
                 SeqToSet(SubSeq(ChildrenOf[sup], 1, pos - 1))
          [] OTHER -> {}
  IN ancestors \cup killerSiblings
     \cup LinkKillersOf(P) \cup MonitorKillersOf(P)

ShouldRestart(child, ps) ==
  CASE RestartType[child] = Permanent -> TRUE
    [] RestartType[child] = Transient -> ps[child].exit = Abnormal
    [] OTHER -> FALSE

RecentWindow(sup, rw, clk) ==
  SelectSeq(rw[sup], LAMBDA t: clk =< t + MaxT[sup])

RestartCount(sup, rw, clk) == Len(RecentWindow(sup, rw, clk))

(* The trigger is one particular terminated child.  In particular,
   rest_for_one never chooses an arbitrary member of a terminated set. *)
AffectedChildren(sup, trigger) ==
  CASE Strategy[sup] = OneForOne -> {trigger}
    [] Strategy[sup] = OneForAll -> SeqToSet(ChildrenOf[sup])
    [] Strategy[sup] = RestForOne ->
         LET children == ChildrenOf[sup]
         IN {children[i] : i \in PositionOf(trigger, children)..Len(children)}
    [] Strategy[sup] = SimpleOneForOne -> {trigger}

====
