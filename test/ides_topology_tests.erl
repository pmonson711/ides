-module(ides_topology_tests).

-include_lib("eunit/include/eunit.hrl").

one_for_one_topology_test() ->
    Children = [
        named_spec(top_o4o_server, my_server, permanent),
        named_spec(top_o4o_statem, my_statem, transient)
    ],
    with_sup(topology_o4o_sup, one_for_one, Children, fun(_Sup) ->
        Target = registered_pid(my_statem),
        {ok, Tree} = ides:ancestors(Target),
        ?assertEqual(
            "topology_o4o_sup (one_for_one, 0/1 in 5s)\n"
            "    my_server (permanent)\n"
            "  * my_statem (transient)\n",
            lists:flatten(ides:format(Target, Tree))
        )
    end).

one_for_all_topology_test() ->
    Children = [
        named_spec(top_o4a_worker_1, worker_1, permanent),
        named_spec(top_o4a_worker_2, worker_2, permanent),
        named_spec(top_o4a_cache, cache, temporary)
    ],
    with_sup(topology_o4a_sup, one_for_all, Children, fun(_Sup) ->
        Target = registered_pid(worker_2),
        {ok, Tree} = ides:ancestors(Target),
        ?assertEqual(
            [registered_pid(worker_1), registered_pid(worker_2), registered_pid(cache)],
            [maps:get(pid, C) || C <- maps:get(children, Tree)]
        ),
        ?assertEqual(
            "topology_o4a_sup (one_for_all, 0/1 in 5s)\n"
            "    worker_1 (permanent)\n"
            "  * worker_2 (permanent)\n"
            "    cache (temporary)\n",
            lists:flatten(ides:format(Target, Tree))
        )
    end).

rest_for_one_topology_test() ->
    Children = [
        named_spec(top_r4o_startup, startup, permanent),
        named_spec(top_r4o_process, process, permanent),
        named_spec(top_r4o_cleanup, cleanup, transient)
    ],
    with_sup(topology_r4o_sup, rest_for_one, Children, fun(_Sup) ->
        Target = registered_pid(process),
        {ok, Tree} = ides:ancestors(Target),
        ?assertEqual(
            [registered_pid(startup), registered_pid(process), registered_pid(cleanup)],
            [maps:get(pid, C) || C <- maps:get(children, Tree)]
        ),
        ?assertEqual(
            "topology_r4o_sup (rest_for_one, 0/1 in 5s)\n"
            "    startup (permanent)\n"
            "  * process (permanent)\n"
            "    cleanup (transient)\n",
            lists:flatten(ides:format(Target, Tree))
        )
    end).

simple_one_for_one_topology_test() ->
    Template = #{
        id => handler,
        start => {ides_test_sup, start_child, []},
        restart => temporary,
        shutdown => 5000,
        type => worker,
        modules => [ides_test_sup]
    },
    with_sup(topology_simple_sup, simple_one_for_one, [Template], fun(Sup) ->
        First = start_dynamic_child(Sup),
        Second = start_dynamic_child(Sup),
        {ok, Tree} = ides:ancestors(First),
        Children = maps:get(children, Tree),
        ?assertEqual(lists:sort([First, Second]), lists:sort([maps:get(pid, C) || C <- Children])),
        ?assertEqual([temporary, temporary], [maps:get(restart_type, C) || C <- Children]),
        ChildLines = lists:flatten([
            case maps:get(pid, Child) =:= First of
                true -> "  * ides_test_sup:child_init/1 (temporary)\n";
                false -> "    ides_test_sup:child_init/1 (temporary)\n"
            end
         || Child <- Children
        ]),
        ?assertEqual(
            "topology_simple_sup (simple_one_for_one, 0/1 in 5s)\n" ++ ChildLines,
            lists:flatten(ides:format(First, Tree))
        )
    end).

named_spec(Id, Name, Restart) ->
    #{
        id => Id,
        start => {ides_test_sup, start_named_child, [Name]},
        restart => Restart,
        shutdown => 5000,
        type => worker,
        modules => [ides_test_sup]
    }.

with_sup(Name, Strategy, Children, Fun) ->
    {ok, Sup} = ides_test_sup:start_link(Name, Strategy, Children),
    unlink(Sup),
    Ref = erlang:monitor(process, Sup),
    try
        Fun(Sup)
    after
        exit(Sup, kill),
        receive
            {'DOWN', Ref, process, Sup, _} -> ok
        after 5000 -> error({cleanup_timeout, Sup})
        end
    end.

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
