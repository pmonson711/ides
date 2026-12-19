-module(ides_march).

-moduledoc "Kill graph analysis and restart logic for ides.".

-export([
    kill_graph/1,
    should_restart/2,
    affected_siblings/1,
    link_info/1,
    monitor_info/1,
    kill_graph_detail/1,
    intensity_info/1,
    init_analysis/1
]).

-doc "An exit reason, including the legacy symbolic `normal` and `abnormal` values.".
-type exit_reason() :: term().
-export_type([exit_reason/0]).

-doc """
Return processes, ports, and registered process names that could cause
`TargetPid` to be killed.

Ordinary supervisors are listed nearest first. Sibling candidates follow
declared start order. Under `one_for_all`, the target itself is excluded.
Temporary siblings never trigger a cascade and are therefore excluded as
killer candidates; transient siblings remain candidates because they can exit
abnormally. `simple_one_for_one` has no declared sibling ordering or cascades.
""".
-spec kill_graph(TargetPid :: pid()) -> {ok, [pid() | port() | {atom(), atom()}]} | {error, term()}.
kill_graph(TargetPid) ->
    case kill_graph_parts(TargetPid) of
        {ok, Ancestors, Siblings, Links, Monitors} ->
            {ok, stable_unique(Ancestors ++ Siblings ++ Links ++ Monitors)};
        {error, _} = Error ->
            Error
    end.

-doc """
Return whether a terminated child `Pid` would be restarted by its supervisor.

`normal` and `abnormal` retain their original symbolic meanings. Real OTP exit
terms are also accepted: transient children do not restart for `normal`,
`shutdown`, or `{shutdown, Term}`, and restart for every other reason.
Temporary children never restart and permanent children always restart.
If no current supervising parent or child spec can be verified, returns false.
""".
-spec should_restart(Pid :: pid(), Reason :: exit_reason()) -> boolean().
should_restart(Pid, ExitReason) ->
    case ides_family:parent_info(Pid) of
        {ok, #{target_restart_type := RestartType}} ->
            should_restart_rule(RestartType, ExitReason);
        {error, _} ->
            false
    end.

-doc """
Return the target and siblings that a supervisor could terminate or restart if
`TargetPid` dies, in declared start order.

This API has no exit-reason argument, so it computes a possibility set rather
than predicting one particular exit. Permanent and transient targets are
considered capable of triggering a cascade (a transient target can exit
abnormally). A temporary target never triggers `one_for_all` or `rest_for_one`,
so only the target itself is returned. Temporary siblings are still included
when another target can trigger a cascade, because OTP terminates them too.
""".
-spec affected_siblings(TargetPid :: pid()) -> {ok, [pid()]} | {error, term()}.
affected_siblings(TargetPid) ->
    case ides_family:parent_info(TargetPid) of
        {ok, Info} ->
            {ok, affected_siblings_rule(Info)};
        {error, _} = Error ->
            Error
    end.

-doc """
Return link information for the given process. A concurrent process exit is
reported as `process_not_alive` rather than escaping as a process_info error.
""".
-spec link_info(Pid :: pid()) -> {ok, ides_family:link_info()} | {error, term()}.
link_info(Pid) when is_pid(Pid) ->
    case erlang:process_info(Pid, [links, trap_exit, status]) of
        [{links, Links}, {trap_exit, Traps}, {status, _}] ->
            {ok, #{
                links => Links -- [Pid],
                traps_exits => Traps
            }};
        undefined ->
            {error, process_not_alive};
        Other ->
            {error, {unexpected_process_info, Other}}
    end;
link_info(_) ->
    {error, not_a_pid}.

-doc """
Return monitor information for the given process.

Both process and port monitors are preserved. A process monitor represented by
`{RegisteredName, Node}` is kept in that form rather than silently discarded.
""".
-spec monitor_info(Pid :: pid()) -> {ok, ides_family:monitor_info()} | {error, term()}.
monitor_info(Pid) when is_pid(Pid) ->
    case erlang:process_info(Pid, [monitors, monitored_by, status]) of
        [{monitors, Monitors}, {monitored_by, MonitoredBy}, {status, _}] ->
            {ok, #{
                monitors => lists:filtermap(fun monitor_entity/1, Monitors),
                monitored_by => MonitoredBy
            }};
        undefined ->
            {error, process_not_alive};
        Other ->
            {error, {unexpected_process_info, Other}}
    end;
monitor_info(_) ->
    {error, not_a_pid}.

-spec monitor_entity(term()) -> {true, pid() | port() | {atom(), atom()}} | false.
monitor_entity({process, Entity}) when is_pid(Entity) -> {true, Entity};
monitor_entity({process, {Name, Node} = Entity}) when is_atom(Name), is_atom(Node) ->
    {true, Entity};
monitor_entity({process, _}) ->
    false;
monitor_entity({port, Port}) when is_port(Port) -> {true, Port};
monitor_entity(_) ->
    false.

-doc """
Return the kill graph tagged by mechanism. Groups are emitted in ancestor,
sibling, link, monitor order; each group retains the runtime order described
by `kill_graph/1`.
""".
-spec kill_graph_detail(TargetPid :: pid()) -> {ok, [ides_family:kill_source()]} | {error, term()}.
kill_graph_detail(TargetPid) ->
    case kill_graph_parts(TargetPid) of
        {ok, Ancestors, Siblings, Links, Monitors} ->
            {ok,
                [{ancestor, P} || P <- Ancestors] ++
                    [{sibling, P} || P <- Siblings] ++
                    [{link, P} || P <- Links] ++
                    [{monitor, P} || P <- Monitors]};
        {error, _} = Error ->
            Error
    end.

-doc """
Return restart intensity information for a supervisor.

OTP 27 and OTP 28 state fields are validated by `ides_otp`. Expired restart
timestamps are filtered even on OTP versions that lazily retain them. Dead
processes, non-supervisors, calls on self, and unknown state layouts return
structured errors; no default `1/5` policy is fabricated.
""".
-spec intensity_info(SupPid :: pid()) -> {ok, ides_family:intensity_info()} | {error, term()}.
intensity_info(SupPid) ->
    case ides_otp:supervisor_state(SupPid) of
        {ok, #{intensity := MaxR, period := MaxT, restarts := Restarts}} ->
            Now = erlang:monotonic_time(second),
            Count = length(ides_otp:active_restarts(Restarts, MaxT, Now)),
            {ok, #{
                max_restarts => MaxR,
                max_period => MaxT,
                current_count => Count,
                remaining => max(0, MaxR - Count)
            }};
        {error, _} = Error ->
            Error
    end.

-doc """
Return a current child-phase snapshot and restart-budget assessment for the
parent supervisor of `Pid`. Running, restarting, and undefined children are
all included. No elapsed initialization time is inferred or measured.
""".
-spec init_analysis(Pid :: pid()) ->
    {ok, ides_family:init_analysis_result()} | {error, term()}.
init_analysis(Pid) ->
    case ides_family:parent_info(Pid) of
        {ok, #{
            sup_pid := SupPid,
            sup_strategy := Strategy,
            children := RuntimeChildren
        }} ->
            case intensity_info(SupPid) of
                {ok, Intensity} ->
                    case build_children(SupPid, Strategy, RuntimeChildren) of
                        {ok, Children} ->
                            WorstCase = length([
                                1
                             || #{counts_against_intensity := true} <- Children
                            ]),
                            Budget = maps:get(
                                remaining,
                                Intensity,
                                max(
                                    0,
                                    maps:get(max_restarts, Intensity) -
                                        maps:get(current_count, Intensity, 0)
                                )
                            ),
                            {ok, #{
                                supervisor => SupPid,
                                sup_strategy => Strategy,
                                sup_intensity => Intensity,
                                target_pid => Pid,
                                total_children => length(Children),
                                children => Children,
                                worst_case_restarts => WorstCase,
                                remaining_budget => Budget
                            }};
                        {error, _} = Error ->
                            Error
                    end;
                {error, _} = Error ->
                    Error
            end;
        {error, _} = Error ->
            Error
    end.

-spec build_children(pid(), ides_family:supervisor_strategy(), [map()]) ->
    {ok, [ides_family:child_init_info()]} | {error, term()}.
build_children(SupPid, Strategy, RuntimeChildren) ->
    build_children(SupPid, Strategy, RuntimeChildren, []).

-spec build_children(pid(), ides_family:supervisor_strategy(), [map()], [map()]) ->
    {ok, [ides_family:child_init_info()]} | {error, term()}.
build_children(_SupPid, _Strategy, [], Acc) ->
    {ok, lists:reverse(Acc)};
build_children(SupPid, Strategy, [Child | Rest], Acc) ->
    case child_with_metadata(SupPid, Strategy, Child) of
        {ok, #{
            id := Id,
            pid := ChildPid,
            phase := Phase,
            restart_type := RestartType,
            shutdown := Shutdown
        }} ->
            Info = #{
                id => Id,
                pid => ChildPid,
                restart_type => RestartType,
                shutdown => Shutdown,
                phase => Phase,
                counts_against_intensity => counts_against_intensity(RestartType)
            },
            build_children(SupPid, Strategy, Rest, [Info | Acc]);
        {error, _} = Error ->
            Error
    end.

-spec child_with_metadata(pid(), ides_family:supervisor_strategy(), map()) ->
    {ok, map()} | {error, term()}.
child_with_metadata(_SupPid, _Strategy, #{restart_type := _, shutdown := _} = Child) ->
    {ok, Child};
child_with_metadata(SupPid, Strategy, #{id := Id, pid := ChildPid, phase := Phase} = Child) ->
    Key =
        case {Strategy, Phase} of
            {simple_one_for_one, running} -> ChildPid;
            {simple_one_for_one, restarting} -> restarting;
            {simple_one_for_one, undefined} -> undefined;
            _ -> Id
        end,
    case ides_otp:child_spec(SupPid, Key, Strategy) of
        {ok, #{restart := RestartType, shutdown := Shutdown}} ->
            {ok, Child#{restart_type => RestartType, shutdown => Shutdown}};
        {error, Reason} ->
            {error, {child_spec_unavailable, Id, Reason}}
    end.

-spec counts_against_intensity(RestartType :: ides_family:child_restart_type()) -> boolean().
counts_against_intensity(permanent) -> true;
counts_against_intensity(transient) -> true;
counts_against_intensity(temporary) -> false.

%% --- Internal ---

-spec kill_graph_parts(pid()) ->
    {ok, [pid()], [pid()], [pid() | port()], [pid() | port() | {atom(), atom()}]}
    | {error, term()}.
kill_graph_parts(TargetPid) ->
    case ides_family:supervisor_ancestors(TargetPid) of
        {ok, [_ | _] = AncestorPids} ->
            case ides_family:parent_info(TargetPid) of
                {ok, Info} ->
                    Siblings = killer_siblings(Info),
                    Links = link_killers(TargetPid),
                    Monitors = monitor_killers(TargetPid),
                    {ok, AncestorPids, Siblings, Links, Monitors};
                {error, _} = Error ->
                    Error
            end;
        {error, no_supervisor_parent} ->
            {error, no_supervisor_parent};
        {error, _} = Error ->
            Error
    end.

-spec killer_siblings(Info :: ides_family:parent_info()) -> [pid()].
killer_siblings(#{
    sup_strategy := one_for_all,
    children := Children,
    target_pid := TargetPid
}) ->
    running_killer_pids([Child || Child <- Children, maps:get(pid, Child) =/= TargetPid]);
killer_siblings(#{
    sup_strategy := rest_for_one,
    children := Children,
    target_position := Position
}) ->
    running_killer_pids(child_prefix(Children, Position - 1));
killer_siblings(_) ->
    [].

-spec running_killer_pids([map()]) -> [pid()].
running_killer_pids(Children) ->
    [
        Pid
     || #{pid := Pid} = Child <- Children,
        is_pid(Pid),
        maps:get(restart_type, Child, unknown) =/= temporary,
        maps:get(restart_type, Child, unknown) =/= unknown
    ].

-spec should_restart_rule(ides_family:child_restart_type(), exit_reason()) -> boolean().
should_restart_rule(permanent, _) -> true;
should_restart_rule(temporary, _) -> false;
should_restart_rule(transient, normal) -> false;
should_restart_rule(transient, shutdown) -> false;
should_restart_rule(transient, {shutdown, _}) -> false;
should_restart_rule(transient, _) -> true.

-spec affected_siblings_rule(Info :: ides_family:parent_info()) -> [pid()].
affected_siblings_rule(#{target_restart_type := temporary, target_pid := TargetPid}) ->
    [TargetPid];
affected_siblings_rule(#{sup_strategy := Strategy, target_pid := TargetPid}) when
    Strategy =:= one_for_one; Strategy =:= simple_one_for_one
->
    [TargetPid];
affected_siblings_rule(#{sup_strategy := one_for_all, children := Children}) ->
    running_pids(Children);
affected_siblings_rule(#{
    sup_strategy := rest_for_one,
    children := Children,
    target_position := Position
}) ->
    running_pids(child_suffix(Children, Position - 1)).

-spec link_killers(Pid :: pid()) -> [pid() | port()].
link_killers(Pid) ->
    case link_info(Pid) of
        {ok, #{traps_exits := true}} ->
            [];
        {ok, #{links := Links, traps_exits := false}} ->
            Links;
        _ ->
            []
    end.

-spec monitor_killers(Pid :: pid()) -> [pid() | port() | {atom(), atom()}].
monitor_killers(Pid) ->
    case monitor_info(Pid) of
        {ok, #{monitors := Monitors}} -> Monitors;
        _ -> []
    end.

-spec running_pids([map()]) -> [pid()].
running_pids(Children) ->
    [Pid || #{pid := Pid} <- Children, is_pid(Pid)].

-spec child_prefix(Children :: [map()], Len :: non_neg_integer()) -> [map()].
child_prefix(_Children, 0) -> [];
child_prefix([], _) -> [];
child_prefix([H | T], N) -> [H | child_prefix(T, N - 1)].

-spec child_suffix(Children :: [map()], Skip :: non_neg_integer()) -> [map()].
child_suffix(Children, 0) -> Children;
child_suffix([], _) -> [];
child_suffix([_ | T], N) -> child_suffix(T, N - 1).

-spec stable_unique(list()) -> list().
stable_unique(List) ->
    stable_unique(List, sets:new(), []).

-spec stable_unique(list(), sets:set(), list()) -> list().
stable_unique([], _Seen, Acc) ->
    lists:reverse(Acc);
stable_unique([Item | Rest], Seen, Acc) ->
    case sets:is_element(Item, Seen) of
        true -> stable_unique(Rest, Seen, Acc);
        false -> stable_unique(Rest, sets:add_element(Item, Seen), [Item | Acc])
    end.
