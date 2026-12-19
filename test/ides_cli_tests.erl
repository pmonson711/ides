-module(ides_cli_tests).

-include_lib("eunit/include/eunit.hrl").

fixture_project() ->
    Parent =
        case os:getenv("TMPDIR") of
            false -> "/tmp";
            Value -> Value
        end,
    Base = filename:join(
        Parent,
        "ides_cli_fixture_" ++ os:getpid() ++ "_" ++
            integer_to_list(erlang:unique_integer([positive, monotonic]))
    ),
    ok = file:make_dir(Base),
    ok = file:make_dir(filename:join(Base, "src")),
    Ebin = filename:join([Base, "_build", "default", "lib", "fixture", "ebin"]),
    ok = filelib:ensure_dir(filename:join(Ebin, "placeholder")),
    ok = file:write_file(
        filename:join([Base, "src", "fixture.app.src"]),
        "{application, fixture, [{vsn, \"0.1.0\"}, {applications, "
        "[kernel, stdlib]}, {modules, []}]}."
    ),
    Sources = [
        {"static_worker.erl",
            "-module(static_worker).\n"
            "-behaviour(gen_server).\n"
            "-export([start_link/0, init/1, handle_call/3, handle_cast/2, handle_info/2]).\n"
            "start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).\n"
            "init([]) -> {ok, #{}}.\n"
            "handle_call(_Req, _From, State) -> {reply, ok, State}.\n"
            "handle_cast(_Msg, State) -> {noreply, State}.\n"
            "handle_info(_Msg, State) -> {noreply, State}.\n"},
        {"static_one_for_one_sup.erl",
            "-module(static_one_for_one_sup).\n"
            "-behaviour(supervisor).\n"
            "-export([start_link/0, init/1]).\n"
            "start_link() -> supervisor:start_link({local, ?MODULE}, ?MODULE, []).\n"
            "init([]) ->\n"
            "    SupFlags = #{strategy => one_for_one, intensity => 3, period => 10},\n"
            "    Children = [\n"
            "        #{id => worker_a, start => {static_worker, start_link, []}, "
            "restart => permanent, type => worker, modules => [static_worker]},\n"
            "        #{id => worker_b, start => {static_worker, start_link, []}, "
            "restart => transient, type => worker, modules => [static_worker]},\n"
            "        #{id => static_simple_one_for_one_sup, start => "
            "{static_simple_one_for_one_sup, start_link, []}, restart => permanent, "
            "type => supervisor, modules => [static_simple_one_for_one_sup]}\n"
            "    ],\n"
            "    {ok, {SupFlags, Children}}.\n"},
        {"static_simple_one_for_one_sup.erl",
            "-module(static_simple_one_for_one_sup).\n"
            "-behaviour(supervisor).\n"
            "-export([start_link/0, init/1]).\n"
            "start_link() -> supervisor:start_link({local, ?MODULE}, ?MODULE, []).\n"
            "init([]) ->\n"
            "    SupFlags = #{strategy => simple_one_for_one, intensity => 5, period => 5},\n"
            "    ChildSpec = #{id => static_worker, start => {static_worker, start_link, []}, "
            "restart => temporary, type => worker, modules => [static_worker]},\n"
            "    {ok, {SupFlags, [ChildSpec]}}.\n"}
    ],
    lists:foreach(
        fun({Name, Source}) ->
            SrcPath = filename:join([Base, "src", Name]),
            ok = file:write_file(SrcPath, Source),
            compile_to_ebin(SrcPath, Ebin, [debug_info])
        end,
        Sources
    ),
    Base.

compile_to_ebin(SrcPath, Ebin, Options) ->
    {ok, Mod, Beam} = compile:file(SrcPath, [binary, report, return_errors] ++ Options),
    true = is_atom(Mod),
    true = is_binary(Beam),
    ok = file:write_file(filename:join(Ebin, atom_to_list(Mod) ++ ".beam"), Beam).

cleanup(Base) ->
    file:del_dir_r(Base).

with_fixture(Fun) ->
    Base = fixture_project(),
    try
        Fun(Base)
    after
        cleanup(Base)
    end.

full_tree_test() ->
    with_fixture(fun(Base) ->
        {ok, Out} = ides_cli:run([Base]),
        Flat = lists:flatten(Out),
        ?assert(string:find(Flat, "static_one_for_one_sup (one_for_one)") =/= nomatch),
        ?assert(string:find(Flat, "worker_a (permanent)") =/= nomatch),
        ?assert(
            string:find(Flat, "static_simple_one_for_one_sup (simple_one_for_one, permanent)") =/=
                nomatch
        ),
        ?assertEqual(nomatch, string:find(Flat, "* "))
    end).

target_by_module_test() ->
    with_fixture(fun(Base) ->
        {ok, Out} = ides_cli:run([Base, "--target", "static_worker"]),
        Flat = lists:flatten(Out),
        ?assert(string:find(Flat, "* worker_a") =/= nomatch),
        ?assert(string:find(Flat, "* worker_b") =/= nomatch),
        ?assert(string:find(Flat, "* static_worker (temporary)") =/= nomatch)
    end).

target_by_id_marks_only_requested_instance_test() ->
    with_fixture(fun(Base) ->
        {ok, Out} = ides_cli:run([Base, "--target", "worker_a"]),
        Flat = lists:flatten(Out),
        ?assert(string:find(Flat, "* worker_a") =/= nomatch),
        ?assertEqual(nomatch, string:find(Flat, "* worker_b")),
        ?assertEqual(nomatch, string:find(Flat, "* static_worker"))
    end).

target_by_tree_path_test() ->
    with_fixture(fun(Base) ->
        {ok, Out} = ides_cli:run([
            Base,
            "--target",
            "static_one_for_one_sup/worker_b"
        ]),
        Flat = lists:flatten(Out),
        ?assert(string:find(Flat, "* worker_b") =/= nomatch),
        ?assertEqual(nomatch, string:find(Flat, "* worker_a"))
    end).

target_not_found_test() ->
    with_fixture(fun(Base) ->
        {error, Out, 1} = ides_cli:run([Base, "--target", "nope"]),
        ?assert(string:find(lists:flatten(Out), "target 'nope' not found") =/= nomatch)
    end).

warnings_flag_test() ->
    with_fixture(fun(Base) ->
        {ok, Out} = ides_cli:run([Base, "--warnings"]),
        Flat = lists:flatten(Out),
        ?assert(
            string:find(
                Flat,
                "ides: warning: dynamic child spec: static_simple_one_for_one_sup"
            ) =/= nomatch
        )
    end).

no_warnings_by_default_test() ->
    with_fixture(fun(Base) ->
        {ok, Out} = ides_cli:run([Base]),
        ?assertEqual(nomatch, string:find(lists:flatten(Out), "warning:"))
    end).

partial_loader_error_is_visible_with_warnings_test() ->
    with_fixture(fun(Base) ->
        Ebin = filename:join([Base, "_build", "default", "lib", "fixture", "ebin"]),
        ok = file:write_file(filename:join(Ebin, "broken.beam"), <<"broken">>),
        {ok, Out} = ides_cli:run([Base, "--warnings"]),
        Flat = lists:flatten(Out),
        ?assert(string:find(Flat, "static_one_for_one_sup") =/= nomatch),
        ?assert(string:find(Flat, "ides: error:") =/= nomatch),
        ?assert(string:find(Flat, "broken.beam") =/= nomatch),
        ?assert(string:find(Flat, "loading:") =/= nomatch)
    end).

fatal_loader_error_does_not_print_empty_success_test() ->
    with_fixture(fun(Base) ->
        Ebin = filename:join([Base, "_build", "default", "lib", "fixture", "ebin"]),
        lists:foreach(
            fun(Path) -> ok = file:delete(Path) end,
            filelib:wildcard(filename:join(Ebin, "*.beam"))
        ),
        ok = file:write_file(filename:join(Ebin, "broken.beam"), <<"broken">>),
        {error, Out, 1} = ides_cli:run([Base]),
        Flat = lists:flatten(Out),
        ?assert(string:find(Flat, "static analysis failed") =/= nomatch),
        ?assert(string:find(Flat, "broken.beam") =/= nomatch),
        ?assertEqual(nomatch, string:find(Flat, "worker_a (permanent)"))
    end).

fatal_parser_errors_are_clear_test() ->
    with_fixture(fun(Base) ->
        Ebin = filename:join([Base, "_build", "default", "lib", "fixture", "ebin"]),
        compile_to_ebin(filename:join([Base, "src", "static_one_for_one_sup.erl"]), Ebin, []),
        compile_to_ebin(
            filename:join([Base, "src", "static_simple_one_for_one_sup.erl"]), Ebin, []
        ),
        {error, Out, 1} = ides_cli:run([Base, "--warnings"]),
        Flat = lists:flatten(Out),
        ?assert(string:find(Flat, "parsing:") =/= nomatch),
        ?assert(string:find(Flat, "no_debug_info") =/= nomatch),
        ?assert(string:find(Flat, "static analysis failed") =/= nomatch)
    end).

deps_option_includes_dependency_beams_test() ->
    with_fixture(fun(Base) ->
        DepEbin = filename:join([Base, "_build", "default", "lib", "dep", "ebin"]),
        ok = filelib:ensure_dir(filename:join(DepEbin, "placeholder")),
        DepSrc = filename:join(Base, "dep_sup.erl"),
        ok = file:write_file(
            DepSrc,
            "-module(dep_sup).\n-behaviour(supervisor).\n-export([init/1]).\n"
            "init([]) -> {ok, {#{}, []}}.\n"
        ),
        compile_to_ebin(DepSrc, DepEbin, [debug_info]),
        {ok, WithoutDeps} = ides_cli:run([Base]),
        ?assertEqual(nomatch, string:find(lists:flatten(WithoutDeps), "dep_sup")),
        {ok, WithDeps} = ides_cli:run([Base, "--deps"]),
        ?assert(string:find(lists:flatten(WithDeps), "dep_sup (one_for_one)") =/= nomatch)
    end).

help_test() ->
    ?assertMatch({ok, _}, ides_cli:run(["--help"])),
    ?assertMatch({ok, _}, ides_cli:run(["-h"])).

missing_path_usage_error_test() ->
    ?assertMatch({error, _, 2}, ides_cli:run([])).

unknown_flag_usage_error_test() ->
    ?assertMatch({error, _, 2}, ides_cli:run(["--bogus", "x"])).

missing_build_test() ->
    with_fixture(fun(Base) ->
        ok = file:del_dir_r(filename:join(Base, "_build")),
        ?assertMatch({error, _, 1}, ides_cli:run([Base]))
    end).

missing_project_test() ->
    ?assertMatch({error, _, 1}, ides_cli:run(["/nonexistent/project/path"])).
