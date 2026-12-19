-module(ides_tests).

-include_lib("eunit/include/eunit.hrl").

exports_test() ->
    Expected = [
        {affected_siblings, 1},
        {ancestors, 1},
        {format, 2},
        {format_detail, 3},
        {format_init_analysis, 1},
        {format_pretty, 2},
        {init_analysis, 1},
        {intensity_info, 1},
        {kill_graph, 1},
        {kill_graph_detail, 1},
        {link_info, 1},
        {monitor_info, 1},
        {print, 2},
        {print_detail, 3},
        {print_init_analysis, 1},
        {print_pretty, 2},
        {should_restart, 2}
    ],
    Exports = [E || {Name, _} = E <- ides:module_info(exports), Name =/= module_info],
    ?assertEqual(lists:sort(Expected), lists:sort(Exports)).

%% --- Pure formatting (dead pids must not invent an intensity policy) ---

format_one_for_one_test() ->
    Target = dead_pid(),
    Tree = #{
        name => "my_sup",
        pid => dead_pid(),
        type => supervisor,
        strategy => one_for_one,
        children => [
            #{name => "my_server", pid => dead_pid(), type => worker, restart_type => permanent},
            #{name => "my_statem", pid => Target, type => worker, restart_type => transient}
        ]
    },
    Expected =
        "my_sup (one_for_one)\n"
        "    my_server (permanent)\n"
        "  * my_statem (transient)\n",
    ?assertEqual(Expected, lists:flatten(ides:format(Target, Tree))),
    ?assertEqual(Expected, lists:flatten(ides:format_pretty(Target, Tree))).

format_nested_and_temporary_test() ->
    Target = dead_pid(),
    Tree = #{
        name => "app_sup",
        pid => dead_pid(),
        type => supervisor,
        strategy => one_for_one,
        children => [
            #{
                name => "sup1",
                pid => dead_pid(),
                type => supervisor,
                strategy => one_for_all,
                restart_type => permanent,
                children => [
                    #{
                        name => "worker_1",
                        pid => dead_pid(),
                        type => worker,
                        restart_type => permanent
                    },
                    #{name => "worker_2", pid => Target, type => worker, restart_type => temporary}
                ]
            }
        ]
    },
    ?assertEqual(
        "app_sup (one_for_one)\n"
        "    sup1 (one_for_all, permanent)\n"
        "        worker_1 (permanent)\n"
        "      * worker_2 (temporary)\n",
        lists:flatten(ides:format(Target, Tree))
    ).

format_root_target_test() ->
    Root = dead_pid(),
    Tree = #{
        name => "root_sup", pid => Root, type => supervisor, strategy => one_for_one, children => []
    },
    ?assertEqual("* root_sup (one_for_one)\n", lists:flatten(ides:format(Root, Tree))),
    ?assertEqual("* root_sup (one_for_one)\n", lists:flatten(ides:format_pretty(Root, Tree))).

format_detail_empty_test() ->
    {Target, Tree} = detail_tree(),
    ?assertEqual(
        "detail_sup (one_for_one)\n"
        "  * detail_worker (permanent)\n"
        "\n"
        "Kill Graph:\n"
        "  (none)\n",
        lists:flatten(ides:format_detail(Target, Tree, []))
    ).

format_detail_one_of_each_source_test() ->
    {Target, Tree} = detail_tree(),
    Ancestor = list_to_pid("<0.9001.0>"),
    Sibling = list_to_pid("<0.9002.0>"),
    Link = list_to_pid("<0.9003.0>"),
    Monitor = {registered_worker, 'node@example'},
    Sources = [{monitor, Monitor}, {link, Link}, {sibling, Sibling}, {ancestor, Ancestor}],
    Expected = lists:flatten(
        io_lib:format(
            "detail_sup (one_for_one)~n"
            "  * detail_worker (permanent)~n"
            "~nKill Graph:~n"
            "  ancestors: ~p~n"
            "  siblings : ~p~n"
            "  links    : ~p~n"
            "  monitors : ~p~n",
            [Ancestor, Sibling, Link, Monitor]
        )
    ),
    ?assertEqual(Expected, lists:flatten(ides:format_detail(Target, Tree, Sources))).

format_detail_duplicates_overlap_and_group_order_test() ->
    {Target, Tree} = detail_tree(),
    P = list_to_pid("<0.9010.0>"),
    Q = list_to_pid("<0.9011.0>"),
    %% Deliberately interleave groups, repeat sources, and use one pid under
    %% every mechanism. Formatting groups and sorts each mechanism but does
    %% not erase either repetitions or cross-mechanism overlap.
    Sources = [
        {monitor, P},
        {link, P},
        {ancestor, Q},
        {sibling, P},
        {ancestor, P},
        {link, P},
        {monitor, P}
    ],
    Expected = lists:flatten(
        io_lib:format(
            "detail_sup (one_for_one)~n"
            "  * detail_worker (permanent)~n"
            "~nKill Graph:~n"
            "  ancestors: ~p, ~p~n"
            "  siblings : ~p~n"
            "  links    : ~p, ~p~n"
            "  monitors : ~p, ~p~n",
            [P, Q, P, P, P, P, P]
        )
    ),
    ?assertEqual(Expected, lists:flatten(ides:format_detail(Target, Tree, Sources))).

detail_tree() ->
    Target = dead_pid(),
    Tree = #{
        name => "detail_sup",
        pid => dead_pid(),
        type => supervisor,
        strategy => one_for_one,
        children => [
            #{name => "detail_worker", pid => Target, type => worker, restart_type => permanent}
        ]
    },
    {Target, Tree}.

format_init_analysis_brutal_kill_test() ->
    Sup = list_to_pid("<0.9100.0>"),
    Target = list_to_pid("<0.9101.0>"),
    Result = #{
        supervisor => Sup,
        sup_strategy => one_for_one,
        sup_intensity => #{max_restarts => 2, max_period => 5, current_count => 0, remaining => 2},
        target_pid => Target,
        total_children => 1,
        children => [
            #{
                id => worker,
                pid => Target,
                restart_type => permanent,
                shutdown => brutal_kill,
                phase => running,
                counts_against_intensity => true
            }
        ],
        worst_case_restarts => 1,
        remaining_budget => 2
    },
    ?assertEqual(
        "Supervisor: <0.9100.0> (one_for_one, max 2/5s, 2 restarts remaining)\n"
        "Total children: 1\n"
        "Worst-case restart count: 1\n"
        "\n"
        "Children:\n"
        "    * worker  (permanent, shutdown=brutal_kill)\n"
        "Remaining budget: 2. Worst case: 1.\n",
        lists:flatten(ides:format_init_analysis(Result))
    ).

%% --- Parent and root validation ---

ancestors_no_proc_lib_test() ->
    {Pid, Ref} = start_peer(),
    ?assertEqual({error, no_supervisor_parent}, ides:ancestors(Pid)),
    ?assertEqual({error, no_supervisor_parent}, ides_family:parent_info(Pid)),
    stop_monitored(Pid, Ref).

ancestors_dead_process_test() ->
    Pid = dead_pid(),
    ?assertEqual({error, process_not_alive}, ides:ancestors(Pid)),
    ?assertEqual({error, process_not_alive}, ides:link_info(Pid)),
    ?assertEqual({error, process_not_alive}, ides:monitor_info(Pid)).

root_supervisor_test() ->
    Children = [child_spec(root_worker, permanent)],
    with_supervisor(runtime_root_sup, one_for_one, Children, fun(Sup) ->
        Worker = child_pid(root_worker, Sup),
        {ok, Tree} = ides:ancestors(Sup),
        ?assertEqual(Sup, maps:get(pid, Tree)),
        ?assertEqual(one_for_one, maps:get(strategy, Tree)),
        ?assertEqual([Worker], [maps:get(pid, C) || C <- maps:get(children, Tree)]),
        ?assertEqual({error, no_supervisor_parent}, ides_family:parent_info(Sup)),
        ?assertEqual({error, no_supervisor_parent}, ides:kill_graph(Sup)),
        ?assertEqual({error, no_supervisor_parent}, ides:kill_graph_detail(Sup)),
        ?assertEqual({error, no_supervisor_parent}, ides:affected_siblings(Sup)),
        ?assertEqual({error, no_supervisor_parent}, ides:init_analysis(Sup)),
        ?assertNot(ides:should_restart(Sup, abnormal))
    end).

stale_proc_lib_parent_is_not_used_test() ->
    Children = [child_spec(stale_worker, permanent)],
    with_supervisor(runtime_stale_sup, one_for_one, Children, fun(Sup) ->
        Worker = child_pid(stale_worker, Sup),
        %% Keep a real supervisor later in the list, but make the direct parent
        %% an ordinary process. APIs must not skip ahead and query the stale sup.
        ok = ides_test_sup:command(Worker, {set_ancestors, [self(), Sup]}),
        ?assertEqual({error, no_supervisor_parent}, ides_family:parent_info(Worker)),
        ?assertEqual({error, no_supervisor_parent}, ides:ancestors(Worker)),
        ?assertEqual({error, no_supervisor_parent}, ides:kill_graph(Worker)),
        ?assertNot(ides:should_restart(Worker, abnormal))
    end).

%% --- rest_for_one: declared first/middle/last order ---

rest_for_one_first_child_test() ->
    with_rest_for_one(fun(Sup, First, Middle, Last) ->
        ?assertEqual({ok, [Sup]}, ides:kill_graph(First)),
        ?assertEqual({ok, [{ancestor, Sup}, {link, Sup}]}, ides:kill_graph_detail(First)),
        ?assertEqual({ok, [First, Middle, Last]}, ides:affected_siblings(First))
    end).

rest_for_one_middle_child_test() ->
    with_rest_for_one(fun(Sup, First, Middle, Last) ->
        ?assertEqual({ok, [Sup, First]}, ides:kill_graph(Middle)),
        ?assertEqual(
            {ok, [{ancestor, Sup}, {sibling, First}, {link, Sup}]},
            ides:kill_graph_detail(Middle)
        ),
        ?assertEqual({ok, [Middle, Last]}, ides:affected_siblings(Middle))
    end).

rest_for_one_last_child_test() ->
    with_rest_for_one(fun(Sup, First, Middle, Last) ->
        ?assertEqual({ok, [Sup, First, Middle]}, ides:kill_graph(Last)),
        ?assertEqual(
            {ok, [
                {ancestor, Sup},
                {sibling, First},
                {sibling, Middle},
                {link, Sup}
            ]},
            ides:kill_graph_detail(Last)
        ),
        ?assertEqual({ok, [Last]}, ides:affected_siblings(Last))
    end).

rest_for_one_temporary_candidate_does_not_cascade_test() ->
    Children = [
        child_spec(temporary_first, temporary),
        child_spec(permanent_second, permanent),
        child_spec(transient_third, transient)
    ],
    with_supervisor(runtime_r4o_temporary, rest_for_one, Children, fun(Sup) ->
        Temporary = child_pid(temporary_first, Sup),
        Second = child_pid(permanent_second, Sup),
        Third = child_pid(transient_third, Sup),
        ?assertEqual({ok, [Sup]}, ides:kill_graph(Second)),
        ?assertEqual({ok, [Sup, Second]}, ides:kill_graph(Third)),
        ?assertEqual({ok, [Temporary]}, ides:affected_siblings(Temporary)),
        ?assertEqual({ok, [Second, Third]}, ides:affected_siblings(Second))
    end).

rest_for_one_tree_output_uses_start_order_test() ->
    Children = [
        named_child_spec(first, runtime_r4o_first, permanent),
        named_child_spec(middle, runtime_r4o_middle, transient),
        named_child_spec(last, runtime_r4o_last, permanent)
    ],
    with_supervisor(runtime_r4o_format, rest_for_one, 2, 60, Children, fun(_Sup) ->
        First = registered_pid(runtime_r4o_first),
        Middle = registered_pid(runtime_r4o_middle),
        Last = registered_pid(runtime_r4o_last),
        {ok, Tree} = ides:ancestors(Middle),
        ?assertEqual([First, Middle, Last], [maps:get(pid, C) || C <- maps:get(children, Tree)]),
        Expected =
            "runtime_r4o_format (rest_for_one, 0/2 in 60s)\n"
            "    runtime_r4o_first (permanent)\n"
            "  * runtime_r4o_middle (transient)\n"
            "    runtime_r4o_last (permanent)\n",
        ?assertEqual(Expected, lists:flatten(ides:format(Middle, Tree))),
        ?assertEqual(Expected, lists:flatten(ides:format_pretty(Middle, Tree)))
    end).

with_rest_for_one(Fun) ->
    Children = [
        child_spec(first, permanent),
        child_spec(middle, transient),
        child_spec(last, permanent)
    ],
    with_supervisor(runtime_r4o, rest_for_one, 4, 60, Children, fun(Sup) ->
        Fun(Sup, child_pid(first, Sup), child_pid(middle, Sup), child_pid(last, Sup))
    end).

%% --- one_for_all, temporary candidates, and real exit reasons ---

one_for_all_excludes_self_and_temporary_killers_test() ->
    Children = [
        child_spec(permanent_a, permanent),
        child_spec(transient_b, transient),
        child_spec(temporary_c, temporary)
    ],
    with_supervisor(runtime_o4a, one_for_all, Children, fun(Sup) ->
        A = child_pid(permanent_a, Sup),
        B = child_pid(transient_b, Sup),
        Temporary = child_pid(temporary_c, Sup),
        ?assertEqual({ok, [Sup, B]}, ides:kill_graph(A)),
        ?assertEqual({ok, [Sup, A]}, ides:kill_graph(B)),
        ?assertEqual({ok, [Sup, A, B]}, ides:kill_graph(Temporary)),
        ?assertEqual(
            {ok, [{ancestor, Sup}, {sibling, B}, {link, Sup}]},
            ides:kill_graph_detail(A)
        ),
        ?assertEqual({ok, [A, B, Temporary]}, ides:affected_siblings(A)),
        ?assertEqual({ok, [Temporary]}, ides:affected_siblings(Temporary))
    end).

should_restart_real_exit_reasons_test() ->
    Children = [
        child_spec(permanent_reason, permanent),
        child_spec(transient_reason, transient),
        child_spec(temporary_reason, temporary)
    ],
    with_supervisor(runtime_reasons, one_for_one, Children, fun(Sup) ->
        Permanent = child_pid(permanent_reason, Sup),
        Transient = child_pid(transient_reason, Sup),
        Temporary = child_pid(temporary_reason, Sup),
        Reasons = [
            normal, shutdown, {shutdown, requested}, abnormal, killed, {badmatch, bad}, make_ref()
        ],
        TransientExpected = [false, false, false, true, true, true, true],
        ?assertEqual([true || _ <- Reasons], [ides:should_restart(Permanent, R) || R <- Reasons]),
        ?assertEqual(TransientExpected, [ides:should_restart(Transient, R) || R <- Reasons]),
        ?assertEqual([false || _ <- Reasons], [ides:should_restart(Temporary, R) || R <- Reasons])
    end).

%% --- simple_one_for_one metadata and exact isolation ---

simple_one_for_one_pool_test() ->
    Template = #{
        id => handler,
        start => {ides_test_sup, start_child, []},
        restart => temporary,
        shutdown => 2345,
        type => worker,
        modules => [ides_test_sup]
    },
    with_supervisor(runtime_simple_pool, simple_one_for_one, [Template], fun(Sup) ->
        First = start_dynamic_child(Sup),
        Second = start_dynamic_child(Sup),
        ?assertEqual({ok, [First]}, ides:affected_siblings(First)),
        ?assertEqual({ok, [Second]}, ides:affected_siblings(Second)),
        ?assertEqual({ok, [Sup]}, ides:kill_graph(First)),
        ?assertEqual({ok, [Sup]}, ides:kill_graph(Second)),
        ?assertEqual({ok, [{ancestor, Sup}, {link, Sup}]}, ides:kill_graph_detail(First)),
        ?assertNot(ides:should_restart(First, normal)),
        ?assertNot(ides:should_restart(First, abnormal)),
        {ok, Tree} = ides:ancestors(First),
        ?assertEqual(simple_one_for_one, maps:get(strategy, Tree)),
        ?assertEqual(
            [temporary, temporary],
            [maps:get(restart_type, C) || C <- maps:get(children, Tree)]
        ),
        {ok, Analysis} = ides:init_analysis(First),
        ?assertEqual(2, maps:get(total_children, Analysis)),
        ?assertEqual(0, maps:get(worst_case_restarts, Analysis)),
        ?assertEqual([2345, 2345], [maps:get(shutdown, C) || C <- maps:get(children, Analysis)])
    end).

%% --- Links, monitors, races, and ports ---

link_killers_and_trap_exit_test() ->
    {Peer, PeerRef} = start_peer(),
    Children = [child_spec(link_worker, permanent)],
    try
        with_supervisor(runtime_link_sup, one_for_one, Children, fun(Sup) ->
            Worker = child_pid(link_worker, Sup),
            {ok, #{links := InitialLinks, traps_exits := false}} = ides:link_info(Worker),
            ?assertEqual([Sup], InitialLinks),
            ok = ides_test_sup:command(Worker, {link, Peer}),
            {ok, #{links := Links, traps_exits := false}} = ides:link_info(Worker),
            ?assertEqual(lists:sort([Peer, Sup]), lists:sort(Links)),
            {ok, Killers} = ides:kill_graph(Worker),
            ?assert(lists:member(Peer, Killers)),
            ok = ides_test_sup:command(Worker, {trap_exit, true}),
            {ok, #{traps_exits := true}} = ides:link_info(Worker),
            {ok, TrappingKillers} = ides:kill_graph(Worker),
            ?assertNot(lists:member(Peer, TrappingKillers)),
            ok = ides_test_sup:command(Worker, {unlink, Peer})
        end)
    after
        stop_monitored(Peer, PeerRef)
    end.

port_link_is_preserved_test() ->
    Port = open_port({spawn, "/bin/cat"}, []),
    Children = [child_spec(port_link_worker, permanent)],
    try
        with_supervisor(runtime_port_link_sup, one_for_one, Children, fun(Sup) ->
            Worker = child_pid(port_link_worker, Sup),
            ok = ides_test_sup:command(Worker, {link, Port}),
            {ok, #{links := Links}} = ides:link_info(Worker),
            ?assert(lists:member(Port, Links)),
            {ok, Killers} = ides:kill_graph(Worker),
            ?assert(lists:member(Port, Killers)),
            ok = ides_test_sup:command(Worker, {unlink, Port})
        end)
    after
        close_port(Port)
    end.

monitor_registered_name_port_and_monitored_by_test() ->
    Name = runtime_monitor_target,
    {Target, TargetRef} = start_peer(),
    true = register(Name, Target),
    {Observer, ObserverRef} = start_peer(),
    Test = self(),
    Observer !
        {run, fun() ->
            Ref = erlang:monitor(process, Test),
            Test ! {observer_ready, self(), Ref},
            receive
                stop -> ok
            after 5000 -> error(observer_stop_timeout)
            end
        end},
    ObserverRefForMonitor =
        receive
            {observer_ready, Observer, Ref1} -> Ref1
        after 5000 -> error(observer_monitor_timeout)
        end,
    ProcessRef = erlang:monitor(process, {Name, node()}),
    Port = open_port({spawn, "/bin/cat"}, []),
    PortRef = erlang:monitor(port, Port),
    try
        {ok, #{monitors := Monitors, monitored_by := MonitoredBy}} = ides:monitor_info(Test),
        ?assert(lists:member({Name, node()}, Monitors)),
        ?assert(lists:member(Port, Monitors)),
        ?assert(lists:member(Observer, MonitoredBy)),
        erlang:demonitor(ProcessRef, [flush]),
        erlang:demonitor(PortRef, [flush]),
        erlang:demonitor(ObserverRefForMonitor, [flush])
    after
        close_port(Port),
        erlang:demonitor(ProcessRef, [flush]),
        erlang:demonitor(PortRef, [flush]),
        stop_monitored(Observer, ObserverRef),
        stop_monitored(Target, TargetRef)
    end.

%% --- Non-default intensity, real restart, and deterministic expiry ---

intensity_info_rejects_dead_and_non_supervisors_test() ->
    ?assertEqual({error, process_not_alive}, ides:intensity_info(dead_pid())),
    {Pid, Ref} = start_peer(),
    try
        ?assertEqual({error, not_a_supervisor}, ides:intensity_info(Pid)),
        ?assertEqual({error, not_a_supervisor}, ides:intensity_info(self()))
    after
        stop_monitored(Pid, Ref)
    end.

intensity_nondefault_restart_test() ->
    Children = [child_spec(intensity_worker, transient)],
    with_supervisor(runtime_intensity, one_for_one, 4, 60, Children, fun(Sup) ->
        ?assertEqual(
            {ok, #{max_restarts => 4, max_period => 60, current_count => 0, remaining => 4}},
            ides:intensity_info(Sup)
        ),
        New = restart_with_real_reason(Sup, intensity_worker, {real, crash}),
        ?assert(is_pid(New)),
        ?assertEqual(
            {ok, #{max_restarts => 4, max_period => 60, current_count => 1, remaining => 3}},
            ides:intensity_info(Sup)
        )
    end).

intensity_expiry_test_() ->
    {timeout, 15, fun intensity_expiry/0}.

intensity_expiry() ->
    Children = [child_spec(expiry_worker, transient)],
    with_supervisor(runtime_expiry, one_for_one, 4, 1, Children, fun(Sup) ->
        _ = restart_with_real_reason(Sup, expiry_worker, {real, expiry}),
        %% Expiry is intentionally time-dependent. Poll the actual OTP state
        %% instead of sleeping for a guessed interval or requiring a read to
        %% win a race with the next monotonic-second boundary.
        Expired = await(
            fun() ->
                case ides:intensity_info(Sup) of
                    {ok, #{current_count := 0} = Info} -> {ok, Info};
                    _ -> false
                end
            end,
            4000
        ),
        ?assertEqual(4, maps:get(max_restarts, Expired)),
        ?assertEqual(1, maps:get(max_period, Expired)),
        ?assertEqual(4, maps:get(remaining, Expired))
    end).

active_restart_threshold_test() ->
    Now = 10000,
    Restarts = [Now, Now - 59, Now - 60, Now - 61],
    ?assertEqual([Now, Now - 59, Now - 60], ides_otp:active_restarts(Restarts, 60, Now)).

%% --- Real running/restarting/undefined init phases ---

init_analysis_all_phases_test_() ->
    {timeout, 15, fun init_analysis_all_phases/0}.

init_analysis_all_phases() ->
    Attempts = atomics:new(1, []),
    Children = [
        child_spec(stable_init, permanent, 5000),
        #{
            id => restarting_init,
            start => {ides_test_sup, start_flaky_child, [Attempts]},
            restart => transient,
            shutdown => brutal_kill,
            type => worker,
            modules => [ides_test_sup]
        },
        #{
            id => undefined_init,
            start => {ides_test_sup, ignore_child, []},
            restart => permanent,
            shutdown => infinity,
            type => worker,
            modules => [ides_test_sup]
        }
    ],
    with_supervisor(runtime_init_phases, one_for_one, 100000, 60, Children, fun(Sup) ->
        Stable = child_pid(stable_init, Sup),
        Flaky = child_pid(restarting_init, Sup),
        {undefined_init, undefined, worker, _} = lists:keyfind(
            undefined_init, 1, supervisor:which_children(Sup)
        ),
        Ref = erlang:monitor(process, Flaky),
        Flaky ! {exit, deliberate_restart},
        receive
            {'DOWN', Ref, process, Flaky, deliberate_restart} -> ok
        after 5000 -> error(restarting_child_down_timeout)
        end,
        await(
            fun() ->
                case lists:keyfind(restarting_init, 1, supervisor:which_children(Sup)) of
                    {restarting_init, restarting, worker, _} -> {ok, restarting};
                    _ -> false
                end
            end,
            5000
        ),
        {ok, Analysis} = ides:init_analysis(Stable),
        Infos = maps:get(children, Analysis),
        ?assertEqual(
            [stable_init, restarting_init, undefined_init],
            [maps:get(id, I) || I <- Infos]
        ),
        ?assertEqual([running, restarting, undefined], [maps:get(phase, I) || I <- Infos]),
        ?assertEqual([Stable, undefined, undefined], [maps:get(pid, I) || I <- Infos]),
        ?assertEqual([permanent, transient, permanent], [maps:get(restart_type, I) || I <- Infos]),
        ?assertEqual([5000, brutal_kill, infinity], [maps:get(shutdown, I) || I <- Infos]),
        ?assertEqual(3, maps:get(total_children, Analysis)),
        ?assertEqual(3, maps:get(worst_case_restarts, Analysis)),
        Output = lists:flatten(ides:format_init_analysis(Analysis)),
        ?assert(string:find(Output, "shutdown=brutal_kill, phase=restarting") =/= nomatch),
        ?assert(string:find(Output, "shutdown=infinity, phase=undefined") =/= nomatch)
    end).

%% --- Fixtures and synchronization helpers ---

child_spec(Id, Restart) ->
    child_spec(Id, Restart, 5000).

child_spec(Id, Restart, Shutdown) ->
    #{
        id => Id,
        start => {ides_test_sup, start_child, []},
        restart => Restart,
        shutdown => Shutdown,
        type => worker,
        modules => [ides_test_sup]
    }.

named_child_spec(Id, Name, Restart) ->
    (child_spec(Id, Restart))#{start => {ides_test_sup, start_named_child, [Name]}}.

with_supervisor(Name, Strategy, Children, Fun) ->
    with_supervisor(Name, Strategy, 1, 5, Children, Fun).

with_supervisor(Name, Strategy, Intensity, Period, Children, Fun) ->
    {ok, Sup} = ides_test_sup:start_link(Name, Strategy, Intensity, Period, Children),
    unlink(Sup),
    Ref = erlang:monitor(process, Sup),
    try
        Fun(Sup)
    after
        stop_monitored(Sup, Ref)
    end.

-spec child_pid(term(), pid()) -> pid().
child_pid(Id, Sup) ->
    {Id, Pid, _, _} = lists:keyfind(Id, 1, supervisor:which_children(Sup)),
    true = is_pid(Pid),
    Pid.

-spec registered_pid(atom()) -> pid().
registered_pid(Name) ->
    Pid = erlang:whereis(Name),
    true = is_pid(Pid),
    Pid.

-spec start_dynamic_child(pid()) -> pid().
start_dynamic_child(Sup) ->
    {ok, Pid} = supervisor:start_child(Sup, []),
    true = is_pid(Pid),
    Pid.

start_peer() ->
    spawn_monitor(fun() ->
        receive
            {run, Fun} -> Fun();
            stop -> ok
        after 30000 -> ok
        end
    end).

stop_monitored(Pid, Ref) ->
    exit(Pid, kill),
    receive
        {'DOWN', Ref, process, Pid, _Reason} -> ok
    after 5000 -> error({cleanup_timeout, Pid})
    end.

dead_pid() ->
    {Pid, Ref} = spawn_monitor(fun() -> ok end),
    receive
        {'DOWN', Ref, process, Pid, normal} -> Pid
    after 5000 -> error(dead_pid_timeout)
    end.

close_port(Port) ->
    try port_close(Port) of
        _ -> ok
    catch
        _:_ -> ok
    end.

restart_with_real_reason(Sup, Id, Reason) ->
    Old = child_pid(Id, Sup),
    Ref = erlang:monitor(process, Old),
    Old ! {exit, Reason},
    receive
        {'DOWN', Ref, process, Old, Reason} -> ok
    after 5000 -> error({real_exit_down_timeout, Id, Reason})
    end,
    await_new_child(Sup, Id, Old).

await_new_child(Sup, Id, OldPid) ->
    await(
        fun() ->
            case lists:keyfind(Id, 1, supervisor:which_children(Sup)) of
                {Id, Pid, _, _} when is_pid(Pid), Pid =/= OldPid -> {ok, Pid};
                _ -> false
            end
        end,
        5000
    ).

await(Fun, TimeoutMs) ->
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    await_until(Fun, Deadline).

await_until(Fun, Deadline) ->
    case Fun() of
        {ok, Value} ->
            Value;
        false ->
            case erlang:monotonic_time(millisecond) >= Deadline of
                true ->
                    error(await_timeout);
                false ->
                    receive
                    after 10 -> await_until(Fun, Deadline)
                    end
            end
    end.
