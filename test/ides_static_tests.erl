-module(ides_static_tests).

-include_lib("eunit/include/eunit.hrl").

with_temp_dir(Fun) ->
    Parent =
        case os:getenv("TMPDIR") of
            false -> "/tmp";
            Value -> Value
        end,
    Base = filename:join(
        Parent,
        "ides_static_" ++ os:getpid() ++ "_" ++
            integer_to_list(erlang:unique_integer([positive, monotonic]))
    ),
    ok = file:make_dir(Base),
    try
        Fun(Base)
    after
        file:del_dir_r(Base)
    end.

compile_source(Module, Source, Options) ->
    with_temp_dir(fun(Dir) ->
        Path = filename:join(Dir, atom_to_list(Module) ++ ".erl"),
        ok = file:write_file(Path, Source),
        case compile:file(Path, [binary, report, return_errors, return_warnings] ++ Options) of
            {ok, Module, Beam} -> Beam;
            {ok, Module, Beam, _Warnings} -> Beam;
            Error -> erlang:error({fixture_compile_failed, Error})
        end
    end).

compile_support_file(Path) ->
    case compile:file(Path, [debug_info, binary, report, return_errors, return_warnings]) of
        {ok, _Module, Beam} -> Beam;
        {ok, _Module, Beam, _Warnings} -> Beam;
        Error -> erlang:error({fixture_compile_failed, Path, Error})
    end.

support_beams() ->
    [compile_support_file(F) || F <- lists:sort(filelib:wildcard("priv/support/static_*.erl"))].

support_beams(Modules) ->
    [
        compile_support_file(filename:join("priv/support", atom_to_list(Module) ++ ".erl"))
     || Module <- Modules
    ].

tree_for(Modules) ->
    {ok, Tree} = ides_static:supervisor_tree(support_beams(Modules)),
    Tree.

find_tree(Module, Trees) ->
    hd([T || T <- Trees, maps:get(module, T) =:= Module]).

find_child(Id, Parent) ->
    hd([C || C <- maps:get(children, Parent), maps:get(id, C) =:= Id]).

supervisor_tree_from_support_beams_test() ->
    {ok, #{tree := Tree, errors := []}} = ides_static:supervisor_tree(support_beams()),
    RootModules = lists:sort([maps:get(module, S) || S <- Tree]),
    ?assertEqual(
        [
            static_all_strategies_sup,
            static_nested_root_sup,
            static_one_for_one_sup,
            static_rest_for_one_sup,
            static_simple_one_for_one_sup
        ],
        RootModules
    ).

supervisor_tree_specific_module_test() ->
    #{tree := Tree} = tree_for([static_one_for_one_sup, static_worker]),
    [Sup] = Tree,
    ?assertEqual(one_for_one, maps:get(strategy, Sup)),
    ?assertEqual(#{max_restarts => 3, max_period => 10}, maps:get(intensity, Sup)),
    [ChildA, ChildB] = maps:get(children, Sup),
    ?assertEqual(worker_a, maps:get(id, ChildA)),
    ?assertEqual([static_one_for_one_sup, worker_a], maps:get(path, ChildA)),
    ?assertEqual("worker_a", maps:get(name, ChildA)),
    ?assertEqual(static_worker, maps:get(module, ChildA)),
    ?assertEqual(worker, maps:get(type, ChildA)),
    ?assertEqual(permanent, maps:get(restart_type, ChildA)),
    ?assertEqual(transient, maps:get(restart_type, ChildB)).

intensity_info_test() ->
    Tree = tree_for([static_one_for_one_sup, static_worker]),
    ?assertEqual(
        {ok, #{max_restarts => 3, max_period => 10}},
        ides_static:intensity_info(static_one_for_one_sup, Tree)
    ),
    ?assertEqual({error, not_found}, ides_static:intensity_info(static_worker, Tree)).

exact_child_targets_have_distinct_paths_test() ->
    Tree = tree_for([static_one_for_one_sup, static_worker]),
    {ok, WorkerA} = ides_static:find_by_target("worker_a", Tree),
    {ok, WorkerB} = ides_static:find_by_target("worker_b", Tree),
    ?assertEqual({path, [static_one_for_one_sup, worker_a]}, WorkerA),
    ?assertEqual({path, [static_one_for_one_sup, worker_b]}, WorkerB),
    ?assertNotEqual(WorkerA, WorkerB),
    ?assertEqual({ok, static_worker}, ides_static:find_by_target("static_worker", Tree)),
    ?assertEqual(
        {ok, static_one_for_one_sup},
        ides_static:find_by_target("static_one_for_one_sup", Tree)
    ),
    ?assertEqual(
        WorkerA,
        element(2, ides_static:find_by_target("static_one_for_one_sup/worker_a", Tree))
    ).

exact_format_marks_only_requested_duplicate_module_child_test() ->
    Tree = tree_for([static_one_for_one_sup, static_worker]),
    {ok, WorkerA} = ides_static:find_by_target("worker_a", Tree),
    ?assertEqual(
        "static_one_for_one_sup (one_for_one)\n"
        "  * worker_a (permanent)\n"
        "    worker_b (transient)\n",
        lists:flatten(ides_static:format(WorkerA, Tree))
    ),
    {ok, WorkerB} = ides_static:find_by_target("worker_b", Tree),
    ?assertEqual(
        "static_one_for_one_sup (one_for_one)\n"
        "    worker_a (permanent)\n"
        "  * worker_b (transient)\n",
        lists:flatten(ides_static:format(WorkerB, Tree))
    ).

module_format_intentionally_marks_all_instances_test() ->
    Tree = tree_for([static_one_for_one_sup, static_worker]),
    Output = lists:flatten(ides_static:format(static_worker, Tree)),
    ?assert(string:find(Output, "  * worker_a (permanent)") =/= nomatch),
    ?assert(string:find(Output, "  * worker_b (transient)") =/= nomatch).

format_root_target_test() ->
    Tree = tree_for([static_one_for_one_sup, static_worker]),
    ?assertEqual(
        "* static_one_for_one_sup (one_for_one)\n"
        "    worker_a (permanent)\n"
        "    worker_b (transient)\n",
        lists:flatten(ides_static:format(static_one_for_one_sup, Tree))
    ).

exact_nested_format_includes_restart_type_test() ->
    Tree = tree_for([static_nested_root_sup, static_nested_child_sup, static_worker]),
    ?assertEqual(
        "static_nested_root_sup (one_for_one)\n"
        "    nested_sup (rest_for_one, permanent)\n"
        "        nested_worker (permanent)\n",
        lists:flatten(ides_static:format_tree(Tree))
    ).

format_tree_has_no_target_marker_test() ->
    Tree = tree_for([static_one_for_one_sup, static_worker]),
    ?assertEqual(nomatch, string:find(lists:flatten(ides_static:format_tree(Tree)), "* ")).

exact_siblings_exclude_self_by_path_test() ->
    Tree = tree_for([static_rest_for_one_sup, static_worker, static_other_worker]),
    {ok, RestWorkerB} = ides_static:find_by_target("rest_worker_b", Tree),
    ?assertEqual(
        {ok, [static_worker, static_other_worker]},
        ides_static:siblings(RestWorkerB, Tree)
    ),
    OneForOneTree = tree_for([static_one_for_one_sup, static_worker]),
    {ok, WorkerA} = ides_static:find_by_target("worker_a", OneForOneTree),
    ?assertEqual({ok, [static_worker]}, ides_static:siblings(WorkerA, OneForOneTree)).

rest_for_one_prefix_and_temporary_trigger_test() ->
    Tree = tree_for([static_rest_for_one_sup, static_worker, static_other_worker]),
    {ok, RestWorkerA} = ides_static:find_by_target("rest_worker_a", Tree),
    {ok, RestWorkerB} = ides_static:find_by_target("rest_worker_b", Tree),
    ?assertEqual({ok, [static_rest_for_one_sup]}, ides_static:kill_graph(RestWorkerA, Tree)),
    ?assertEqual(
        {ok, [static_rest_for_one_sup, static_worker]},
        ides_static:kill_graph(RestWorkerB, Tree)
    ).

one_for_all_excludes_temporary_trigger_test() ->
    Tree = tree_for([static_all_strategies_sup, static_worker, static_other_worker]),
    {ok, Child1} = ides_static:find_by_target("child_1", Tree),
    {ok, Child2} = ides_static:find_by_target("child_2", Tree),
    ?assertEqual(
        {ok, [static_all_strategies_sup, static_worker]},
        ides_static:kill_graph(Child1, Tree)
    ),
    ?assertEqual(
        {ok, [static_all_strategies_sup, static_worker]},
        ides_static:kill_graph(Child2, Tree)
    ).

exact_kill_graph_does_not_mix_one_for_one_instances_test() ->
    Tree = tree_for([static_one_for_one_sup, static_worker]),
    {ok, WorkerA} = ides_static:find_by_target("worker_a", Tree),
    {ok, WorkerB} = ides_static:find_by_target("worker_b", Tree),
    ?assertEqual({ok, [static_one_for_one_sup]}, ides_static:kill_graph(WorkerA, Tree)),
    ?assertEqual({ok, [static_one_for_one_sup]}, ides_static:kill_graph(WorkerB, Tree)).

ancestors_nested_and_root_test() ->
    Tree = tree_for([static_nested_root_sup, static_nested_child_sup, static_worker]),
    ?assertEqual({ok, []}, ides_static:ancestors(static_nested_root_sup, Tree)),
    {ok, NestedWorker} = ides_static:find_by_target("nested_worker", Tree),
    ?assertEqual(
        {ok, [static_nested_root_sup, static_nested_child_sup]},
        ides_static:ancestors(NestedWorker, Tree)
    ).

root_simple_one_for_one_has_dynamic_warning_test() ->
    #{warnings := Warnings} = tree_for([static_simple_one_for_one_sup, static_worker]),
    ?assert(lists:member({dynamic_child_spec, static_simple_one_for_one_sup}, Warnings)).

missing_beam_is_fatal_test() ->
    {error, Failure} = ides_static:supervisor_tree(["/definitely/nonexistent/ides/tree.beam"]),
    ?assertEqual(beam_loading_failed, maps:get(reason, Failure)),
    ?assertMatch([_], maps:get(errors, Failure)).

partial_loader_failure_retains_tree_and_diagnostic_test() ->
    [SupBeam] = support_beams([static_one_for_one_sup]),
    [WorkerBeam] = support_beams([static_worker]),
    {ok, T} = ides_static:supervisor_tree([
        SupBeam,
        WorkerBeam,
        "/definitely/nonexistent/ides/partial-tree.beam"
    ]),
    ?assertMatch([_], maps:get(errors, T)),
    ?assertEqual([static_one_for_one_sup], [maps:get(module, N) || N <- maps:get(tree, T)]).

no_debug_info_root_is_fatal_with_diagnostics_test() ->
    Source =
        "-module(static_no_debug_sup).\n"
        "-behaviour(supervisor).\n-export([init/1]).\n"
        "init([]) -> {ok, {#{}, []}}.\n",
    Beam = compile_source(static_no_debug_sup, Source, []),
    {error, Failure} = ides_static:supervisor_tree([Beam]),
    ?assertEqual(no_supervision_tree, maps:get(reason, Failure)),
    ?assertMatch([#{reason := no_debug_info}], maps:get(errors, Failure)),
    ?assertMatch([#{reason := no_debug_info}], maps:get(warnings, Failure)).

nested_unparseable_supervisor_remains_supervisor_test() ->
    RootSource =
        "-module(static_unparseable_root).\n-behaviour(supervisor).\n-export([init/1]).\n"
        "init([]) -> {ok, {#{}, [#{id => broken_sup,"
        " start => {static_dynamic_sup, start_link, []}, type => supervisor}]}}.\n",
    DynamicSource =
        "-module(static_dynamic_sup).\n-behaviour(supervisor).\n-export([init/1]).\n"
        "init([]) -> {ok, {#{}, children()}}.\nchildren() -> [].\n",
    RootBeam = compile_source(static_unparseable_root, RootSource, [debug_info]),
    DynamicBeam = compile_source(static_dynamic_sup, DynamicSource, [debug_info]),
    {ok, T} = ides_static:supervisor_tree([RootBeam, DynamicBeam]),
    [Root] = maps:get(tree, T),
    [Nested] = maps:get(children, Root),
    ?assertEqual(supervisor, maps:get(type, Nested)),
    ?assertEqual(unknown, maps:get(strategy, Nested)),
    ?assertEqual(unknown, maps:get(children_status, Nested)),
    ?assertEqual([], maps:get(children, Nested)),
    ?assertMatch([_], maps:get(errors, T)),
    ?assert(
        lists:any(
            fun
                ({unparseable_supervisor, static_dynamic_sup, _}) -> true;
                (_) -> false
            end,
            maps:get(warnings, T)
        )
    ).

cycle_detection_test() ->
    ASource =
        "-module(static_cycle_a).\n-behaviour(supervisor).\n-export([init/1]).\n"
        "init([]) -> {ok, {#{}, [#{id => b,"
        " start => {static_cycle_b, start_link, []}, type => supervisor}]}}.\n",
    BSource =
        "-module(static_cycle_b).\n-behaviour(supervisor).\n-export([init/1]).\n"
        "init([]) -> {ok, {#{}, [#{id => a,"
        " start => {static_cycle_a, start_link, []}, type => supervisor}]}}.\n",
    Beams = [
        compile_source(static_cycle_a, ASource, [debug_info]),
        compile_source(static_cycle_b, BSource, [debug_info])
    ],
    {ok, T} = ides_static:supervisor_tree(Beams),
    ?assertEqual(2, length(maps:get(tree, T))),
    ?assert(
        lists:any(
            fun
                ({cyclic_supervisor, _}) -> true;
                (_) -> false
            end,
            maps:get(warnings, T)
        )
    ),
    Output = lists:flatten(ides_static:format_tree(T)),
    ?assert(string:find(Output, "children unknown") =/= nomatch).

find_process_and_not_found_test() ->
    Tree = tree_for([static_one_for_one_sup, static_worker]),
    ?assertEqual(
        {ok, static_one_for_one_sup},
        ides_static:find_process_by_name("static_one_for_one_sup", Tree)
    ),
    ?assertEqual({error, not_found}, ides_static:find_process_by_name("nonexistent", Tree)),
    ?assertEqual({error, not_found}, ides_static:find_by_target("nope", Tree)),
    ?assertEqual({error, not_found}, ides_static:siblings(nope, Tree)).

arbitrary_target_does_not_create_atom_test() ->
    Tree = tree_for([static_one_for_one_sup, static_worker]),
    Target = "ides_static_target_that_must_not_exist_938475634",
    ?assertEqual({error, not_found}, ides_static:find_by_target(Target, Tree)),
    ?assertError(badarg, list_to_existing_atom(Target)).

parent_and_path_fields_test() ->
    Tree = tree_for([static_nested_root_sup, static_nested_child_sup, static_worker]),
    [Root] = maps:get(tree, Tree),
    ?assertEqual(undefined, maps:get(parent, Root)),
    ?assertEqual(undefined, maps:get(parent_path, Root)),
    [Nested] = maps:get(children, Root),
    ?assertEqual(static_nested_root_sup, maps:get(parent, Nested)),
    ?assertEqual([static_nested_root_sup], maps:get(parent_path, Nested)),
    ?assertEqual([static_nested_root_sup, nested_sup], maps:get(path, Nested)).

%% The demo integration fixture compiles source files to in-memory BEAMs, so a
%% clean checkout does not need examples/demo_app/_build.
demo_app_beams() ->
    Files = lists:sort(filelib:wildcard("examples/demo_app/src/*.erl")),
    ?assert(Files =/= []),
    [compile_support_file(F) || F <- Files].

demo_app_test_() ->
    {setup, fun demo_app_beams/0, fun(Beams) ->
        [
            fun() ->
                {ok, #{tree := Tree}} = ides_static:supervisor_tree(Beams),
                DemoSup = find_tree(demo_sup, Tree),
                ?assertEqual(one_for_one, maps:get(strategy, DemoSup)),
                ?assertEqual(#{max_restarts => 1, max_period => 5}, maps:get(intensity, DemoSup)),
                ?assertEqual(4, length(maps:get(children, DemoSup))),
                ?assertEqual(
                    [demo_db_pool, demo_web_sup, demo_cache, demo_metrics],
                    [maps:get(module, C) || C <- maps:get(children, DemoSup)]
                )
            end,
            fun() ->
                {ok, #{tree := Tree}} = ides_static:supervisor_tree(Beams),
                WebSup = find_child(demo_web_sup, find_tree(demo_sup, Tree)),
                ?assertEqual(rest_for_one, maps:get(strategy, WebSup)),
                ?assertEqual(
                    [demo_router, demo_handler_sup],
                    [maps:get(module, C) || C <- maps:get(children, WebSup)]
                ),
                HandlerSup = find_child(demo_handler_sup, WebSup),
                ?assertEqual(one_for_all, maps:get(strategy, HandlerSup)),
                ?assertEqual(3, length(maps:get(children, HandlerSup)))
            end,
            fun() ->
                {ok, #{tree := Tree}} = ides_static:supervisor_tree(Beams),
                DBPool = find_child(demo_db_pool, find_tree(demo_sup, Tree)),
                ?assertEqual(simple_one_for_one, maps:get(strategy, DBPool)),
                ?assertEqual(
                    {ok, #{max_restarts => 5, max_period => 5}},
                    ides_static:intensity_info(demo_db_pool, #{
                        tree => Tree, warnings => [], errors => []
                    })
                )
            end,
            fun() ->
                {ok, #{tree := Tree, warnings := Warnings, errors := []}} =
                    ides_static:supervisor_tree(Beams),
                T = #{tree => Tree, warnings => Warnings, errors => []},
                {ok, Killers} = ides_static:kill_graph(demo_auth, T),
                ?assertEqual(
                    [demo_sup, demo_web_sup, demo_handler_sup, demo_api, demo_logger, demo_router],
                    Killers
                ),
                ?assertEqual(
                    {ok, [demo_sup, demo_web_sup, demo_handler_sup]},
                    ides_static:ancestors(demo_auth, T)
                ),
                ?assertEqual({ok, [demo_sup]}, ides_static:ancestors(demo_cache, T)),
                ?assertEqual({ok, []}, ides_static:ancestors(demo_sup, T))
            end,
            fun() ->
                {ok, #{tree := Tree}} = ides_static:supervisor_tree(Beams),
                T = #{tree => Tree, warnings => [], errors => []},
                Output = lists:flatten(ides_static:format(demo_auth, T)),
                ?assert(string:find(Output, "demo_web_sup (rest_for_one, permanent)") =/= nomatch),
                ?assert(
                    string:find(Output, "demo_handler_sup (one_for_all, permanent)") =/= nomatch
                ),
                ?assert(string:find(Output, "* demo_auth") =/= nomatch)
            end
        ]
    end}.
