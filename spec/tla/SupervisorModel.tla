---- MODULE SupervisorModel ----
EXTENDS Naturals, Sequences, FiniteSets, SupervisorTree

(*
  Dynamic, bounded supervisor model.

  The root is assumed to have been started externally.  Every other process
  starts Idle and Terminated.  StartChild performs only the initial transition
  Idle -> Initing.  InitSuccess completes init; InitTimeout fails it.  Runtime
  termination actions require init_phase = Running, so they cannot terminate
  an Idle or Initing child.

  A supervisor restart also enters Initing, but does so directly in
  SupervisorReacts rather than through StartChild: StartChild is initial child
  activation, not dynamic child creation.  OTP actually runs both initial and
  restart init synchronously relative to supervisor callbacks.  This model
  deliberately interleaves init outcomes so startup timeout and restart
  intensity can be checked without modeling Erlang processes or messages.

  SupervisorReacts has an explicit restart-eligible trigger child.  A separate
  NonRestartingExit action retires temporary children and transient children
  that exited normal/shutdown; it never stops or restarts siblings.  For an
  eligible one_for_all/rest_for_one trigger, started non-temporary children in
  the affected set are restarted.  This includes transient siblings stopped by
  the cascade; the cascade's synthetic shutdown does not change their declared
  restart policy.  Idle and Retired children are left alone.

  AbnormalTermination performs direct link propagation atomically.  There is
  no separate LinkKill action, avoiding duplicate propagation of an old exit.
  MonitorCrash is enabled only by CrashesOnDown, an application-code assumption;
  ordinary Erlang DOWN delivery itself never kills a process.
*)

VARIABLES clock, proc_state, restart_window, history

vars == <<clock, proc_state, restart_window, history>>

ProcState == [ state      : {Running, Terminated},
               exit       : ExitReasons,
               type       : ProcTypes,
               init_phase : InitPhases ]

HistoryRec == [ action   : {"Init", "StartChild", "InitSuccess",
                            "InitTimeout", "Tick", "NormalTermination",
                            "ShutdownTermination", "AbnormalTermination",
                            "MonitorCrash", "SupervisorReacts",
                            "NonRestartingExit"},
                pid      : Processes,
                trigger  : Processes,
                restarts : SUBSET Processes,
                victims  : SUBSET Processes,
                expired  : BOOLEAN ]

Event(a, p) ==
  [action |-> a, pid |-> p, trigger |-> Root,
   restarts |-> {}, victims |-> {}, expired |-> FALSE]

VictimEvent(a, p, victim_set) ==
  [action |-> a, pid |-> p, trigger |-> Root,
   restarts |-> {}, victims |-> victim_set, expired |-> FALSE]

ReactionEvent(sup, trigger, restart_set, victim_set) ==
  [action |-> "SupervisorReacts", pid |-> sup, trigger |-> trigger,
   restarts |-> restart_set, victims |-> victim_set, expired |-> FALSE]

Known(p, ps) == ps[p].init_phase \notin {Idle, Retired}
CompletedExit(p, ps) ==
  ps[p].state = Terminated /\ ps[p].init_phase \in {Running, InitTimedOut}
StoppedPhase(phase) == IF phase = Initing THEN Idle ELSE phase

TypeOK ==
  /\ clock \in 0..MaxClock
  /\ proc_state \in [Processes -> ProcState]
  /\ restart_window \in [Processes -> Seq(0..MaxClock)]
  /\ history \in HistoryRec

Init ==
  /\ clock = 0
  /\ proc_state = [p \in Processes |->
       [state |-> IF p = Root THEN Running ELSE Terminated,
        exit  |-> Normal,
        type  |-> IF IsSupervisor(p) THEN SupervisorType ELSE WorkerType,
        init_phase |-> IF p = Root THEN Running ELSE Idle]]
  /\ restart_window = [p \in Processes |-> <<>>]
  /\ history = Event("Init", Root)

StartChild(sup, child) ==
  /\ IsSupervisor(sup)
  /\ proc_state[sup].state = Running
  /\ proc_state[sup].init_phase = Running
  /\ child \in SeqToSet(ChildrenOf[sup])
  /\ proc_state[child].init_phase = Idle
  (* Initial activation follows declaration order and waits for each init
     outcome.  A failed earlier init must be handled before advancing. *)
  /\ \A c \in SeqToSet(ChildrenOf[sup]) : proc_state[c].init_phase /= Initing
  /\ \A i \in 1..(PositionOf(child, ChildrenOf[sup]) - 1) :
       proc_state[ChildrenOf[sup][i]].init_phase \in {Running, Retired}
  /\ proc_state' = [proc_state EXCEPT ![child] =
       [@ EXCEPT !.state = Terminated, !.exit = Normal,
                 !.init_phase = Initing]]
  /\ history' = Event("StartChild", child)
  /\ UNCHANGED <<clock, restart_window>>

InitSuccess(p) ==
  /\ p /= Root
  /\ proc_state[p].init_phase = Initing
  /\ proc_state[ParentOf(p)].state = Running
  /\ proc_state' = [proc_state EXCEPT ![p] =
       [@ EXCEPT !.state = Running, !.exit = Normal, !.init_phase = Running]]
  /\ history' = Event("InitSuccess", p)
  /\ UNCHANGED <<clock, restart_window>>

InitTimeout(p) ==
  /\ p /= Root
  /\ proc_state[p].init_phase = Initing
  /\ proc_state[ParentOf(p)].state = Running
  /\ proc_state' = [proc_state EXCEPT ![p] =
       [@ EXCEPT !.state = Terminated, !.exit = Abnormal,
                 !.init_phase = InitTimedOut]]
  /\ history' = Event("InitTimeout", p)
  /\ UNCHANGED <<clock, restart_window>>

Tick ==
  /\ clock < MaxClock
  /\ clock' = clock + 1
  /\ restart_window' = [p \in Processes |->
       RecentWindow(p, restart_window, clock + 1)]
  /\ history' = [action |-> "Tick", pid |-> Root, trigger |-> Root,
                  restarts |-> {}, victims |-> {},
                  expired |-> \E p \in Processes :
                    RecentWindow(p, restart_window, clock + 1) #
                      RecentWindow(p, restart_window, clock)]
  /\ UNCHANGED proc_state

NormalTermination(p) ==
  /\ proc_state[p].state = Running
  /\ proc_state[p].init_phase = Running
  /\ proc_state' = [proc_state EXCEPT ![p] =
       [@ EXCEPT !.state = Terminated, !.exit = Normal]]
  /\ history' = Event("NormalTermination", p)
  /\ UNCHANGED <<clock, restart_window>>

ShutdownTermination(p) ==
  /\ proc_state[p].state = Running
  /\ proc_state[p].init_phase = Running
  /\ proc_state' = [proc_state EXCEPT ![p] =
       [@ EXCEPT !.state = Terminated, !.exit = Shutdown]]
  /\ history' = Event("ShutdownTermination", p)
  /\ UNCHANGED <<clock, restart_window>>

AbnormalTermination(p) ==
  /\ proc_state[p].state = Running
  /\ proc_state[p].init_phase = Running
  /\ LET link_victims == {q \in Links[p] : q /= p /\ ~TrapsExits[q]
                                 /\ proc_state[q].state = Running}
     IN /\ proc_state' = [q \in Processes |->
             CASE q = p ->
               [proc_state[q] EXCEPT !.state = Terminated, !.exit = Abnormal]
               [] q \in link_victims ->
               [proc_state[q] EXCEPT !.state = Terminated, !.exit = Abnormal]
               [] OTHER -> proc_state[q]]
        /\ history' = VictimEvent("AbnormalTermination", p, link_victims)
  /\ UNCHANGED <<clock, restart_window>>

(* Application-specific self-termination after DOWN; not an OTP primitive. *)
MonitorCrash(p) ==
  /\ CompletedExit(p, proc_state)
  /\ LET victims == {q \in Processes : p \in Monitors[q]
                            /\ CrashesOnDown[q]
                            /\ proc_state[q].state = Running}
     IN /\ victims # {}
        /\ proc_state' = [q \in Processes |->
             CASE q \in victims ->
               [proc_state[q] EXCEPT !.state = Terminated, !.exit = Abnormal]
             [] OTHER -> proc_state[q]]
        /\ history' = VictimEvent("MonitorCrash", p, victims)
  /\ UNCHANGED <<clock, restart_window>>

SupervisorReacts(sup, trigger) ==
  LET children_set == SeqToSet(ChildrenOf[sup])
      affected == AffectedChildren(sup, trigger)
      known == {c \in affected : Known(c, proc_state)}
      to_restart == {c \in known : RestartType[c] # Temporary}
      stop_set == {p \in UNION {Subtree(c) : c \in affected} :
                    Known(p, proc_state)}
      victims == {p \in stop_set : proc_state[p].state = Running
                                  \/ proc_state[p].init_phase = Initing}
      shutdown_set == {p \in Subtree(sup) : Known(p, proc_state)}
      escalation_victims == {p \in DescendantsOf(sup) :
                              proc_state[p].state = Running
                              \/ proc_state[p].init_phase = Initing}
      recent == RecentWindow(sup, restart_window, clock)
      new_entries == [i \in 1..Cardinality(to_restart) |-> clock]
  IN /\ IsSupervisor(sup)
     /\ proc_state[sup].state = Running
     /\ proc_state[sup].init_phase = Running
     /\ trigger \in children_set
     /\ CompletedExit(trigger, proc_state)
     /\ ShouldRestart(trigger, proc_state)
     (* Like OTP's synchronous init callbacks, a supervisor does not begin
        another cascade while an affected direct child is still in init. *)
     /\ \A c \in affected : proc_state[c].init_phase /= Initing
     /\ clock' = clock
     /\ IF RestartCount(sup, restart_window, clock) + Cardinality(to_restart)
             > MaxR[sup]
        THEN (* At most MaxR restarts are allowed; the next one escalates. *)
          /\ restart_window' = [restart_window EXCEPT ![sup] = recent]
          /\ proc_state' = [p \in Processes |->
               CASE p = sup ->
                 [state |-> Terminated, exit |-> Abnormal,
                  type |-> proc_state[p].type,
                  init_phase |-> proc_state[p].init_phase]
                 [] p \in shutdown_set ->
                 [state |-> Terminated, exit |-> Shutdown,
                  type |-> proc_state[p].type,
                  init_phase |-> StoppedPhase(proc_state[p].init_phase)]
                 [] OTHER -> proc_state[p]]
          /\ history' = ReactionEvent(sup, trigger, {}, escalation_victims)
        ELSE
          /\ restart_window' = [restart_window EXCEPT ![sup] =
               recent \o new_entries]
          /\ proc_state' = [p \in Processes |->
               CASE p \in to_restart ->
                 [state |-> Terminated,
                  exit |-> IF p = trigger THEN proc_state[p].exit ELSE Shutdown,
                  type |-> proc_state[p].type, init_phase |-> Initing]
                 [] p \in stop_set ->
                 [state |-> Terminated, exit |-> Shutdown,
                  type |-> proc_state[p].type,
                  init_phase |-> StoppedPhase(proc_state[p].init_phase)]
                 [] OTHER -> proc_state[p]]
          /\ history' = ReactionEvent(sup, trigger, to_restart, victims)

NonRestartingExit(sup, trigger) ==
  /\ IsSupervisor(sup)
  /\ proc_state[sup].state = Running
  /\ proc_state[sup].init_phase = Running
  /\ trigger \in SeqToSet(ChildrenOf[sup])
  /\ CompletedExit(trigger, proc_state)
  /\ ~ShouldRestart(trigger, proc_state)
  /\ proc_state' = [proc_state EXCEPT ![trigger].init_phase = Retired]
  /\ history' = [action |-> "NonRestartingExit", pid |-> sup,
                  trigger |-> trigger, restarts |-> {}, victims |-> {},
                  expired |-> FALSE]
  /\ UNCHANGED <<clock, restart_window>>

Next ==
  \/ Tick
  \/ \E sup \in {s \in Processes : IsSupervisor(s)} :
       \E child \in SeqToSet(ChildrenOf[sup]) : StartChild(sup, child)
  \/ \E p \in Processes : InitSuccess(p)
  \/ \E p \in Processes : InitTimeout(p)
  \/ \E p \in Processes : NormalTermination(p)
  \/ \E p \in Processes : ShutdownTermination(p)
  \/ \E p \in Processes : AbnormalTermination(p)
  \/ \E p \in Processes : MonitorCrash(p)
  \/ \E sup \in {s \in Processes : IsSupervisor(s)} :
       \E trigger \in SeqToSet(ChildrenOf[sup]) : SupervisorReacts(sup, trigger)
  \/ \E sup \in {s \in Processes : IsSupervisor(s)} :
       \E trigger \in SeqToSet(ChildrenOf[sup]) : NonRestartingExit(sup, trigger)

Spec == Init /\ [][Next]_vars

(* ------------------------------- Invariants ---------------------------- *)

TypeAndInitCoherent ==
  /\ TypeOK
  /\ \A p \in Processes :
       /\ (proc_state[p].state = Running) => proc_state[p].init_phase = Running
       /\ (proc_state[p].init_phase \in {Idle, Initing, InitTimedOut, Retired})
            => proc_state[p].state = Terminated

TreeWellFormed ==
  /\ LET ParentsOf[q \in Processes] ==
       IF q = Root THEN {}
       ELSE {sup \in Processes : q \in SeqToSet(ChildrenOf[sup])}
     IN \A p \in Processes \ {Root} : Cardinality(ParentsOf[p]) = 1
  /\ \A p \in Processes : Root \notin SeqToSet(ChildrenOf[p])
  /\ \A p \in Processes : p = Root \/ Root \in AncestorsOf(p)
  /\ \A p \in Processes : \A i, j \in 1..Len(ChildrenOf[p]) :
       ChildrenOf[p][i] = ChildrenOf[p][j] => i = j

StartupCorrect ==
  /\ (history.action = "StartChild") =>
       proc_state[history.pid].init_phase = Initing
  /\ (history.action = "InitSuccess") =>
       proc_state[history.pid].state = Running
       /\ proc_state[history.pid].init_phase = Running
  /\ (history.action = "InitTimeout") =>
       proc_state[history.pid].state = Terminated
       /\ proc_state[history.pid].init_phase = InitTimedOut
       /\ proc_state[history.pid].exit = Abnormal

RestartTypeCorrect ==
  /\ (history.action = "SupervisorReacts") =>
       LET sup == history.pid
           children == SeqToSet(ChildrenOf[sup])
       IN /\ \A c \in history.restarts :
               /\ c \in children
               /\ RestartType[c] # Temporary
               /\ proc_state[c].state = Terminated
               /\ proc_state[c].init_phase = Initing
          /\ proc_state[sup].state = Terminated => history.restarts = {}
          /\ proc_state[sup].state = Running => history.trigger \in history.restarts
  /\ (history.action = "NonRestartingExit") =>
       LET trigger == history.trigger
       IN /\ trigger \in SeqToSet(ChildrenOf[history.pid])
          /\ RestartType[trigger] # Permanent
          /\ RestartType[trigger] = Transient =>
               proc_state[trigger].exit \in {Normal, Shutdown}
          /\ proc_state[trigger].init_phase = Retired
          /\ history.restarts = {} /\ history.victims = {}

StrategySemantics ==
  (history.action = "SupervisorReacts" /\ proc_state[history.pid].state = Running) =>
    LET sup == history.pid
        trigger == history.trigger
        children == ChildrenOf[sup]
        affected == AffectedChildren(sup, trigger)
    IN /\ trigger \in affected
       /\ history.restarts \subseteq affected
       /\ \A c \in affected :
            (c \in history.restarts) <=>
              (RestartType[c] # Temporary
               /\ proc_state[c].init_phase = Initing)
       /\ Strategy[sup] \in {OneForOne, SimpleOneForOne} =>
            history.restarts = {trigger}
       /\ Strategy[sup] = RestForOne =>
            \A i \in 1..(PositionOf(trigger, children) - 1) :
              /\ children[i] \notin history.restarts
              /\ children[i] \notin history.victims

IntensityEscalation ==
  \A sup \in {s \in Processes : IsSupervisor(s)} :
    proc_state[sup].state = Running =>
      RestartCount(sup, restart_window, clock) <= MaxR[sup]

KillGraphCorrect ==
  history.action = "SupervisorReacts" =>
    \A p \in history.victims :
      \E killer \in KillGraph(p) : proc_state[killer].state = Terminated

LinkPropagationCorrect ==
  history.action = "AbnormalTermination" =>
    LET p == history.pid
    IN \A q \in Processes :
      (q \in Links[p] /\ q /= p /\ ~TrapsExits[q]) =>
        proc_state[q].state = Terminated

MonitorCrashInKillGraph ==
  history.action = "MonitorCrash" =>
    \A victim \in history.victims : history.pid \in KillGraph(victim)

KillGraphDeep ==
  \A p \in {q \in Processes : IsWorker(q)} :
    AncestorsOf(p) \subseteq KillGraph(p)

CascadeCorrect ==
  history.action = "SupervisorReacts" =>
    /\ history.victims \subseteq DescendantsOf(history.pid)
    /\ \A p \in history.victims : proc_state[p].state = Terminated

====
