-module(ides_static_parse_tests).

-include_lib("eunit/include/eunit.hrl").

with_temp_dir(Fun) ->
    Parent =
        case os:getenv("TMPDIR") of
            false -> "/tmp";
            Value -> Value
        end,
    Base = filename:join(
        Parent,
        "ides_static_parse_" ++ os:getpid() ++ "_" ++
            integer_to_list(erlang:unique_integer([positive, monotonic]))
    ),
    ok = file:make_dir(Base),
    try
        Fun(Base)
    after
        file:del_dir_r(Base)
    end.

compile_test_beam(ModuleName, SourceBody) ->
    with_temp_dir(fun(Dir) ->
        SrcFile = filename:join(Dir, atom_to_list(ModuleName) ++ ".erl"),
        ok = file:write_file(SrcFile, SourceBody),
        case compile:file(SrcFile, [debug_info, binary, report, return_errors, return_warnings]) of
            {ok, ModuleName, Beam} -> Beam;
            {ok, ModuleName, Beam, _Warnings} -> Beam;
            Error -> erlang:error({fixture_compile_failed, Error})
        end
    end).

compile_init(Module, InitAndHelpers) ->
    Source =
        "-module(" ++ atom_to_list(Module) ++
            ").\n"
            "-behaviour(supervisor).\n"
            "-export([init/1]).\n" ++ InitAndHelpers,
    Beam = compile_test_beam(Module, Source),
    {ok, #{Module := Info}, #{errors := []}} = ides_static_beam:load_beams([Beam]),
    Info.

parse_one_for_one_sup_flags_test() ->
    Info = compile_init(
        test_parse_1,
        "init([]) ->\n"
        "    SupFlags = #{strategy => one_for_one, intensity => 3, period => 10},\n"
        "    {ok, {SupFlags, []}}.\n"
    ),
    ?assertMatch(
        {ok, #{strategy := one_for_one, intensity := 3, period := 10}, []},
        ides_static_parse:parse_init(Info)
    ).

parse_simple_one_for_one_test() ->
    Info = compile_init(
        test_parse_s1o1,
        "init([]) -> {ok, {#{strategy => simple_one_for_one, intensity => 5, period => 60}, []}}.\n"
    ),
    ?assertMatch(
        {ok, #{strategy := simple_one_for_one, intensity := 5, period := 60}, []},
        ides_static_parse:parse_init(Info)
    ).

otp_defaults_test() ->
    Info = compile_init(
        test_parse_defaults,
        "init([]) -> {ok, {#{}, [#{id => w, start => {static_worker, start_link, []}}]}}.\n"
    ),
    {ok, SupFlags, [Child]} = ides_static_parse:parse_init(Info),
    ?assertEqual(#{strategy => one_for_one, intensity => 1, period => 5}, SupFlags),
    ?assertEqual(permanent, maps:get(restart, Child)),
    ?assertEqual(worker, maps:get(type, Child)).

parse_child_specs_test() ->
    Info = compile_init(
        test_parse_kids,
        "init([]) ->\n"
        "    SupFlags = #{strategy => one_for_one, intensity => 1, period => 5},\n"
        "    Children = [\n"
        "        #{id => w1, start => {static_worker, start_link, []},"
        " restart => permanent, type => worker, modules => [static_worker]},\n"
        "        #{id => w2, start => {static_worker, start_link, []},"
        " restart => transient, type => worker, modules => [static_worker]}\n"
        "    ],\n"
        "    {ok, {SupFlags, Children}}.\n"
    ),
    {ok, _SupFlags, Children} = ides_static_parse:parse_init(Info),
    ?assertEqual(2, length(Children)),
    [Child1, Child2] = Children,
    ?assertEqual(w1, maps:get(id, Child1)),
    ?assertEqual({static_worker, start_link, []}, maps:get(start, Child1)),
    ?assertEqual(permanent, maps:get(restart, Child1)),
    ?assertEqual(worker, maps:get(type, Child1)),
    ?assertEqual(w2, maps:get(id, Child2)),
    ?assertEqual(transient, maps:get(restart, Child2)).

parse_supervisor_child_type_test() ->
    Info = compile_init(
        test_parse_sup_child,
        "init([]) -> {ok, {#{}, [#{id => sub_sup,"
        " start => {test_parse_1, start_link, []}, type => supervisor}]}}.\n"
    ),
    {ok, _SupFlags, [Child]} = ides_static_parse:parse_init(Info),
    ?assertEqual(supervisor, maps:get(type, Child)),
    ?assertEqual(permanent, maps:get(restart, Child)).

parse_tuple_flags_and_child_test() ->
    Info = compile_init(
        test_parse_tuples,
        "init([]) -> {ok, {{one_for_all, 2, 9},"
        " [{w, {static_worker, start_link, []}, transient, 5000, worker, [static_worker]}]}}.\n"
    ),
    {ok, SupFlags, [Child]} = ides_static_parse:parse_init(Info),
    ?assertEqual(#{strategy => one_for_all, intensity => 2, period => 9}, SupFlags),
    ?assertEqual(w, maps:get(id, Child)),
    ?assertEqual({static_worker, start_link, []}, maps:get(start, Child)),
    ?assertEqual(transient, maps:get(restart, Child)),
    ?assertEqual(worker, maps:get(type, Child)).

dynamic_sup_flags_call_test() ->
    Info = compile_init(
        test_dynamic_flags,
        "init([]) -> {ok, {sup_flags(), []}}.\n"
        "sup_flags() -> #{}.\n"
    ),
    ?assertMatch({error, {dynamic_sup_flags, _}}, ides_static_parse:parse_init(Info)).

dynamic_strategy_field_test() ->
    Info = compile_init(
        test_dynamic_strategy,
        "init([]) -> {ok, {#{strategy => strategy()}, []}}.\n"
        "strategy() -> one_for_one.\n"
    ),
    ?assertMatch({error, {dynamic_sup_flag, strategy, _}}, ides_static_parse:parse_init(Info)).

dynamic_intensity_field_test() ->
    Info = compile_init(
        test_dynamic_intensity,
        "init([]) -> {ok, {#{intensity => application:get_env(x, intensity, 1)}, []}}.\n"
    ),
    ?assertMatch({error, {dynamic_sup_flag, intensity, _}}, ides_static_parse:parse_init(Info)).

unbound_sup_flags_test() ->
    Info = compile_init(test_unbound_flags, "init(Flags) -> {ok, {Flags, []}}.\n"),
    ?assertEqual({error, {unbound_variable, 'Flags'}}, ides_static_parse:parse_init(Info)).

unbound_children_test() ->
    Info = compile_init(test_unbound_children, "init(Children) -> {ok, {#{}, Children}}.\n"),
    ?assertEqual({error, {unbound_variable, 'Children'}}, ides_static_parse:parse_init(Info)).

dynamic_children_call_test() ->
    Info = compile_init(
        test_dynamic_children,
        "init([]) -> {ok, {#{}, children()}}.\nchildren() -> [].\n"
    ),
    ?assertMatch({error, {dynamic_children, _}}, ides_static_parse:parse_init(Info)).

dynamic_list_comprehension_test() ->
    Info = compile_init(
        test_dynamic_lc,
        "init([]) -> {ok, {#{}, [child(X) || X <- [a, b]]}}.\n"
        "child(Id) -> #{id => Id, start => {static_worker, start_link, []}}.\n"
    ),
    ?assertMatch({error, {dynamic_children, _}}, ides_static_parse:parse_init(Info)).

conditional_children_case_test() ->
    Info = compile_init(
        test_conditional_children,
        "init([]) -> {ok, {#{}, case application:get_env(x, enabled) of\n"
        "    {ok, true} -> [];\n"
        "    _ -> []\n"
        "end}}.\n"
    ),
    ?assertMatch({error, {conditional_children, _}}, ides_static_parse:parse_init(Info)).

conditional_children_if_test() ->
    Info = compile_init(
        test_conditional_if,
        "init(Flag) -> {ok, {#{}, if Flag -> []; false -> [] end}}.\n"
    ),
    ?assertMatch({error, {conditional_children, _}}, ides_static_parse:parse_init(Info)).

dynamic_child_spec_test() ->
    Info = compile_init(
        test_dynamic_child,
        "init([]) -> {ok, {#{}, [child()]}}.\n"
        "child() -> #{id => w, start => {static_worker, start_link, []}}.\n"
    ),
    ?assertMatch({error, {dynamic_child_spec, _}}, ides_static_parse:parse_init(Info)).

dynamic_child_id_test() ->
    Info = compile_init(
        test_dynamic_child_id,
        "init([]) -> {ok, {#{}, [#{id => child_id(),"
        " start => {static_worker, start_link, []}}]}}.\n"
        "child_id() -> w.\n"
    ),
    ?assertMatch({error, {dynamic_child_field, id, _}}, ides_static_parse:parse_init(Info)).

dynamic_child_start_test() ->
    Info = compile_init(
        test_dynamic_child_start,
        "init([]) -> {ok, {#{}, [#{id => w, start => child_start()}]}}.\n"
        "child_start() -> {static_worker, start_link, []}.\n"
    ),
    ?assertMatch({error, {invalid_child_field, start, _}}, ides_static_parse:parse_init(Info)).

dynamic_mfa_module_test() ->
    Info = compile_init(
        test_dynamic_mfa,
        "init(M) -> {ok, {#{}, [#{id => w, start => {M, start_link, []}}]}}.\n"
    ),
    ?assertMatch({error, {invalid_child_field, start, _}}, ides_static_parse:parse_init(Info)).

dynamic_map_key_test() ->
    Info = compile_init(
        test_dynamic_map_key,
        "init(Key) -> {ok, {#{}, [#{id => w, start => {static_worker, start_link, []},"
        " Key => temporary}]}}.\n"
    ),
    ?assertMatch({error, {dynamic_child_spec, _}}, ides_static_parse:parse_init(Info)).

missing_child_id_test() ->
    Info = compile_init(
        test_missing_id,
        "init([]) -> {ok, {#{}, [#{start => {static_worker, start_link, []}}]}}.\n"
    ),
    ?assertEqual({error, {missing_child_field, id}}, ides_static_parse:parse_init(Info)).

missing_child_start_test() ->
    Info = compile_init(test_missing_start, "init([]) -> {ok, {#{}, [#{id => w}]}}.\n"),
    ?assertEqual({error, {missing_child_field, start}}, ides_static_parse:parse_init(Info)).

invalid_restart_is_not_defaulted_test() ->
    Info = compile_init(
        test_invalid_restart,
        "init([]) -> {ok, {#{}, [#{id => w, start => {static_worker, start_link, []},"
        " restart => sometimes}]}}.\n"
    ),
    ?assertEqual(
        {error, {invalid_child_field, restart, sometimes}},
        ides_static_parse:parse_init(Info)
    ).

invalid_sup_flag_is_not_defaulted_test() ->
    Info = compile_init(
        test_invalid_strategy, "init([]) -> {ok, {#{strategy => whatever}, []}}.\n"
    ),
    ?assertEqual(
        {error, {invalid_sup_flag, strategy, whatever}}, ides_static_parse:parse_init(Info)
    ).

parse_no_abstract_code_test() ->
    Info = #{
        module => test_no_abstr, attributes => [{behaviour, [supervisor]}], exports => [{init, 1}]
    },
    ?assertMatch({error, no_abstract_code}, ides_static_parse:parse_init(Info)).

unsupported_abstract_code_is_controlled_test() ->
    ?assertMatch(
        {error, {unsupported_abstract_code, not_forms}},
        ides_static_parse:parse_init(#{
            module => test_not_forms, attributes => [], exports => [], abstract_code => not_forms
        })
    ),
    ?assertMatch(
        {error, no_init_function},
        ides_static_parse:parse_init(#{
            module => test_bad_form, attributes => [], exports => [], abstract_code => [bad_form]
        })
    ).

parse_not_a_supervisor_test() ->
    Beam = compile_test_beam(
        test_not_sup_parse,
        "-module(test_not_sup_parse).\n-export([init/1]).\ninit([]) -> {ok, #{}}.\n"
    ),
    {ok, #{test_not_sup_parse := Info}, _} = ides_static_beam:load_beams([Beam]),
    ?assertMatch({error, {unexpected_return, _}}, ides_static_parse:parse_init(Info)).
