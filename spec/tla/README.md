# TLA+ Supervisor Model

Bounded TLA+ models of the supervisor behavior relevant to **ides**. The core
is split into `SupervisorTree.tla` (static topology and pure operators) and
`SupervisorModel.tla` (actions and safety invariants).

## Modeled semantics

- **Startup:** the root is externally bootstrapped as `Running`; every other
  process begins `Idle` and `Terminated`. `StartChild` performs initial
  activation (`Idle -> Initing`) in declared child order, with no outstanding
  child init. `InitSuccess` produces a running process and `InitTimeout`
  produces `Terminated/Abnormal/InitTimedOut`. Runtime termination actions are
  disabled unless init previously completed. A supervisor restart enters
  `Initing` directly in `SupervisorReacts`; `StartChild` is not dynamic child
  creation. OTP runs init synchronously, while the model exposes init outcomes
  as separate steps so timeout behavior can be checked.
- **Restart decisions:** `SupervisorReacts(sup, trigger)` has one explicit,
  restart-eligible terminated trigger. `AffectedChildren(sup, trigger)` derives
  `rest_for_one` from the trigger's declared position and includes the trigger
  and *later* children, never earlier children. `one_for_all` uses all children;
  the one-for-one strategies use only the trigger. Started, non-temporary
  affected children enter restart init; subtree members stopped by a cascade
  cannot be left running independently.
- **No-restart exits:** `NonRestartingExit` separately retires temporary
  children and transient children whose exit is `normal` or `shutdown`. It does
  not touch siblings. Temporary children never restart, including during a
  cascade. Transient siblings deliberately stopped by an eligible cascade are
  restarted; their synthetic `shutdown` does not change the declared policy.
- **Sliding intensity window:** matching OTP's inclusive threshold, timestamp
  `t` is live at clock `c` exactly when `c =< t + MaxT`. With discrete ticks
  and `MaxT = 1`, a restart at `t` expires at `t + 2`. `Tick` advances the
  bounded clock and prunes expired entries.
  `SupervisorReacts` and `IntensityEscalation` use `Len` of the *recent* window,
  preserving duplicate timestamps from simultaneous child restarts. `MaxR = N`
  permits `N` restarts in a live window; attempt `N + 1` escalates. Escalation
  terminates the supervisor and its started subtree.
- **Links:** `AbnormalTermination` directly propagates to linked, non-trapping
  running processes. There is no redundant `LinkKill` action that could replay
  an old exit signal.
- **Monitors:** ordinary Erlang monitors only deliver `DOWN`; they do **not**
  inherently kill a process. `CrashesOnDown[p]` is an explicit assumption that
  application code in `p` terminates it after a `DOWN`. Only this assumption
  enables `MonitorCrash` and contributes `MonitorKillersOf` edges.

The topology is static, time is discrete, and `simple_one_for_one` is a finite
static-tree approximation. Exit/link/DOWN handling is structural rather than a
complete model of OTP signal scheduling. Non-window models use `MaxClock = 0`
to keep the exhaustive suite tractable; `MCWindow` exercises ticks and expiry
with `MaxClock = 2`.

## Running checks

From the repository root, the recommended complete check is:

```sh
mise run model
```

The root runner downloads the official TLC jar when necessary and verifies its
SHA-256. A custom `TLA2TOOLS_JAR` is honored only when `TLA_SHA256` is also set.

From this directory, a normal exhaustive check can be run directly with an
explicit Java selection (no bare `mise exec --`):

```sh
MISE_DATA_DIR="${HOME}/.local/share/mise" \
  mise exec java@27.0.1.1+4 -- java -XX:+UseParallelGC \
  -cp "${HOME}/.local/opt/tla-toolbox/1.8.0/toolbox/tla2tools.jar:${HOME}/.local/opt/tla-toolbox/CommunityModules/modules" \
  tlc2.TLC -config MCOneForOne.cfg MCOneForOne.tla
```

Run all positive and expected-failure checks through `make` with:

```sh
MISE_DATA_DIR="${HOME}/.local/share/mise" make check-all \
  JAVA='mise exec java@27.0.1.1+4 -- java'
```

`JAVA`, `TLA2TOOLS_JAR`, `COMMUNITY_MODULES`, `TLA_FLAGS`, and `TLC_FLAGS` are
Makefile overrides. `make check` runs only ordinary models;
`make check-expected-failures` runs only deliberate witnesses. The repository
root `scripts/test-tla.sh` uses the same filename convention.

All configs set `CHECK_DEADLOCK FALSE`: these are bounded safety models with
quiescent states, not liveness/deadlock specifications. This does not make the
reachability checks below unnecessary.

### Ordinary models (must exit successfully)

| Model | Main purpose |
|---|---|
| `MCOneForOne` | Independent restarts; transient normal/shutdown retirement |
| `MCOneForAll` | Full sibling cascades and temporary-child policy |
| `MCRestForOne` | Trigger-relative ordered cascades |
| `MCSimpleOneForOne` | Static simple-one-for-one approximation |
| `MCNestedEscalation` | Parent/child restart-intensity escalation |
| `MCNestedDeep3`, `MCNestedDeep4` | Nested mixed-strategy stop/restart behavior |
| `MCLinkKill` | Direct abnormal-exit link propagation and trap-exit behavior |
| `MCMonitorCrash` | Explicit application-assumed `DOWN` crash, nonfatal ordinary monitor |
| `MCStartup` | Ordered initial startup, timeout, and restart intensity |
| `MCWindow` | Tick, exact window boundary, pruning, and bounded restart counts |

### Deliberate expected failures (must produce an invariant witness)

Each `*ExpectedFailure.tla/.cfg` pair asserts that a particular reachable
witness is absent. A correct run therefore exits nonzero with
`Error: Invariant ... is violated.` The Makefile saves logs under `states/` and
rejects both an unexpected pass and a nonzero parser/spec/tool failure lacking
that deliberate invariant violation.

| Expected-failure model | Required witness |
|---|---|
| `MCStartupStartExpectedFailure` | An initially Idle child reaches `StartChild` |
| `MCStartupTimeoutExpectedFailure` | `StartChild` is followed by `InitTimeout` |
| `MCWindowExpiryExpectedFailure` | A restart exists, then `Tick` prunes it at the exact boundary |
| `MCWindowIntensityExpectedFailure` | `MaxR = 1` allows the first restart and escalates the second |
| `MCOneForAllTemporaryExpectedFailure` | Temporary child retires after `normal`; both siblings remain running |
| `MCOneForOneTransientExpectedFailure` | Transient child retires after `shutdown`; its sibling remains running |
| `MCRestForOneFirstExpectedFailure` | Position 1 restarts positions 1, 2, and 3 |
| `MCRestForOneMiddleExpectedFailure` | Position 2 restarts 2 and 3 while 1 remains running |
| `MCRestForOneLastExpectedFailure` | Position 3 restarts only itself while 1 and 2 remain running |
| `MCLinkKillExpectedFailure` | `p3`'s abnormal exit directly kills `p2`; trapping `p1` survives |
| `MCMonitorCrashExpectedFailure` | Explicit `CrashesOnDown` crashes `m2`; ordinary monitor `m1` survives |

These expected violations are negative controls against disabled actions and
vacuous safety checks. They are not bugs in the supervisor specification.
