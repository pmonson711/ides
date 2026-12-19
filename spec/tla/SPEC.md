# Supervisor Specification Notes

`SupervisorTree.tla` defines static child order, restart policy, kill graphs,
and restart-window operators. `SupervisorModel.tla` defines the bounded state
machine. `MC*.tla/.cfg` files instantiate concrete finite models. See
`README.md` for commands and the expected-failure runner contract.

## State and startup

Each process record contains independent process state (`Running` or
`Terminated`), exit reason (`Normal`, `Shutdown`, or `Abnormal`), process type,
and init phase (`Idle`, `Initing`, `Running`, `InitTimedOut`, or `Retired`).
`Running` in `init_phase` means initialization completed, not that the process
is currently alive.

The root is assumed to have initialized externally. Other processes start
`Idle/Terminated`. Initial `StartChild` actions follow declared child order and
wait for outstanding init outcomes:

```text
Idle -> Initing -> Running             (InitSuccess)
                -> InitTimedOut        (InitTimeout)
```

A restart also enters `Initing`, but is started directly by
`SupervisorReacts`, not by `StartChild`. Runtime normal, shutdown, and abnormal
termination require a running process whose init completed. OTP init is
synchronous; splitting outcomes into observable actions is a deliberate model
abstraction for startup-timeout analysis.

## Supervisor reaction

`SupervisorReacts(sup, trigger)` requires a running supervisor and a particular
terminated child whose policy permits restart. No `CHOOSE` over all terminated
children is used.

- `one_for_one` and the static `simple_one_for_one` approximation affect only
  `trigger`.
- `one_for_all` affects every declared child.
- `rest_for_one` affects `trigger` and children at later positions. Earlier
  children cannot be restart or victim entries for that reaction.

Known non-temporary affected children enter restart init. Temporary children
never restart. Idle and retired children remain inactive. Any running subtree
below an affected supervisor is stopped so it cannot survive independently of
its restarted ancestor.

A temporary child, or a transient child that exited `Normal`/`Shutdown`, is
handled separately by `NonRestartingExit`. That action changes only the
trigger's phase to `Retired`; it cannot cause a sibling cascade. A transient
sibling stopped by an eligible cascade is restarted because the cascade's
synthetic shutdown is not used to rewrite its restart policy.

## Sliding restart window

For supervisor `s`, timestamp `t` is live at clock `c` iff:

```text
c =< t + MaxT[s]
```

This matches OTP's inclusive threshold: a timestamp expires only when the clock
is strictly greater than `t + MaxT[s]`. With discrete ticks and `MaxT = 1`, `t`
therefore expires at `t + 2`. `RecentWindow` filters timestamps,
`RestartCount` takes its sequence length, and `Tick` advances the clock and
prunes all supervisors' windows. Sequence length is essential: several child
restarts may have the same timestamp and must not collapse into a set element.

A reaction compares `recent_count + new_restart_count > MaxR`. Consequently,
`MaxR = N` allows exactly `N` restarts in a live window and escalates on the
next attempt. Escalation terminates the supervisor abnormally and shuts down
its started subtree. `MaxClock` bounds time; non-window scenarios fix it to
zero, while `MCWindow` exercises nonzero ticks.

## Links and monitors

`AbnormalTermination` directly terminates linked running processes that do not
trap exits. Removing the separate `LinkKill` action avoids redundant replay of
old exit signals.

Erlang monitors themselves only send `DOWN`. `CrashesOnDown[p]` explicitly
assumes that `p` contains application code which terminates it after a
`DOWN`. `MonitorCrash` is enabled only for victims with that assumption, and
`MonitorKillersOf` adds only those application-code edges. No invariant or
scenario treats an ordinary unhandled `DOWN` as inherently fatal.

## Safety invariants

| Invariant | Purpose |
|---|---|
| `TypeAndInitCoherent` | Includes `TypeOK`; running processes completed init, and non-running init phases are terminated |
| `TreeWellFormed` | Single parent, unique ordered children, root reachability |
| `StartupCorrect` | Postconditions of `StartChild`, `InitSuccess`, and `InitTimeout` |
| `RestartTypeCorrect` | Restart sets contain only eligible non-temporary direct children; non-restart exits retire correctly |
| `StrategySemantics` | Exact affected-set membership and rest-for-one direction |
| `IntensityEscalation` | Running supervisors never exceed the live-window budget |
| `KillGraphCorrect` | Every supervisor-stopped victim has a terminated killer in its graph |
| `CascadeCorrect` | Victims belong to the reacting supervisor's subtree and are terminated |
| `LinkPropagationCorrect` | Direct abnormal termination reaches non-trapping link partners |
| `MonitorCrashInKillGraph` | Application-assumed DOWN victims have the monitored process in their graph |
| `KillGraphDeep` | Worker kill graphs contain all ancestors |

The `history` record makes action-level invariants and exact reachability
witnesses possible. Its `restarts`, `victims`, and `expired` fields are
instrumentation, not additional supervisor decisions. Ordinary models must
pass all configured invariants. Top-level `*ExpectedFailure` pairs must instead
violate their named negative invariant with the documented witness; a parser
or evaluation error does not count as a successful expected failure.
