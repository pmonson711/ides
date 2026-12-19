-module(ides_static_beam_tests).

-include_lib("eunit/include/eunit.hrl").

with_temp_dir(Fun) ->
    Parent =
        case os:getenv("TMPDIR") of
            false -> "/tmp";
            Value -> Value
        end,
    Base = filename:join(
        Parent,
        "ides_static_beam_" ++ os:getpid() ++ "_" ++
            integer_to_list(erlang:unique_integer([positive, monotonic]))
    ),
    ok = file:make_dir(Base),
    try
        Fun(Base)
    after
        file:del_dir_r(Base)
    end.

compile_test_beam(ModuleName, SourceBody) ->
    compile_test_beam(ModuleName, SourceBody, [debug_info]).

compile_test_beam(ModuleName, SourceBody, Options) ->
    with_temp_dir(fun(Dir) ->
        SrcFile = filename:join(Dir, atom_to_list(ModuleName) ++ ".erl"),
        ok = file:write_file(SrcFile, SourceBody),
        case compile:file(SrcFile, [binary, report, return_errors, return_warnings] ++ Options) of
            {ok, ModuleName, Beam} -> Beam;
            {ok, ModuleName, Beam, _Warnings} -> Beam;
            Error -> erlang:error({fixture_compile_failed, Error})
        end
    end).

supervisor_source(Module) ->
    "-module(" ++ atom_to_list(Module) ++
        ").\n"
        "-behaviour(supervisor).\n"
        "-export([start_link/0, init/1]).\n"
        "start_link() -> supervisor:start_link({local, ?MODULE}, ?MODULE, []).\n"
        "init([]) -> {ok, {#{strategy => one_for_one, intensity => 1, period => 5}, []}}.\n".

gen_server_source(Module) ->
    "-module(" ++ atom_to_list(Module) ++
        ").\n"
        "-behaviour(gen_server).\n"
        "-export([start_link/0, init/1, handle_call/3, handle_cast/2, handle_info/2]).\n"
        "start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).\n"
        "init([]) -> {ok, #{}}.\n"
        "handle_call(_R, _F, S) -> {reply, ok, S}.\n"
        "handle_cast(_M, S) -> {noreply, S}.\n"
        "handle_info(_M, S) -> {noreply, S}.\n".

load_supervisor_beam_test() ->
    Beam = compile_test_beam(test_beam_sup, supervisor_source(test_beam_sup)),
    {ok, BeamMap, Diagnostics} = ides_static_beam:load_beams([Beam]),
    ?assertEqual(#{errors => [], warnings => []}, Diagnostics),
    #{test_beam_sup := Info} = BeamMap,
    ?assertEqual(test_beam_sup, maps:get(module, Info)),
    ?assertEqual({binary_beam, test_beam_sup}, maps:get(source, Info)),
    ?assert(is_list(maps:get(attributes, Info))),
    ?assert(is_list(maps:get(exports, Info))),
    ?assert(is_list(maps:get(abstract_code, Info))).

load_non_supervisor_beam_test() ->
    Beam = compile_test_beam(test_beam_gen, gen_server_source(test_beam_gen)),
    {ok, BeamMap, #{errors := []}} = ides_static_beam:load_beams([Beam]),
    ?assert(maps:is_key(test_beam_gen, BeamMap)),
    ?assertNot(ides_static_beam:is_supervisor(maps:get(test_beam_gen, BeamMap))).

is_supervisor_test() ->
    Beam = compile_test_beam(test_sup_check, supervisor_source(test_sup_check)),
    {ok, #{test_sup_check := Info}, _} = ides_static_beam:load_beams([Beam]),
    ?assert(ides_static_beam:is_supervisor(Info)).

no_debug_info_binary_beam_test() ->
    Beam = compile_test_beam(test_no_debug_sup, supervisor_source(test_no_debug_sup), []),
    {ok, #{test_no_debug_sup := Info}, Diagnostics} = ides_static_beam:load_beams([Beam]),
    ?assertNot(maps:is_key(abstract_code, Info)),
    ?assertEqual(no_debug_info, maps:get(abstract_code_error, Info)),
    ?assertMatch(#{errors := [], warnings := [#{reason := no_debug_info}]}, Diagnostics),
    ?assertMatch({error, no_debug_info}, ides_static_parse:parse_init(Info)).

no_debug_info_file_beam_test() ->
    Beam = compile_test_beam(test_no_debug_file_sup, supervisor_source(test_no_debug_file_sup), []),
    with_temp_dir(fun(Dir) ->
        Path = filename:join(Dir, "test_no_debug_file_sup.beam"),
        ok = file:write_file(Path, Beam),
        {ok, #{test_no_debug_file_sup := Info}, Diagnostics} = ides_static_beam:load_beams([Path]),
        ?assertEqual(Path, maps:get(source, Info)),
        ?assertMatch(#{warnings := [#{source := Path, reason := no_debug_info}]}, Diagnostics)
    end).

missing_file_diagnostic_test() ->
    Path = "/definitely/nonexistent/ides/missing.beam",
    {error, Diagnostics} = ides_static_beam:load_beams([Path]),
    ?assertMatch(#{errors := [#{severity := error, source := Path}]}, Diagnostics),
    [#{reason := Reason}] = maps:get(errors, Diagnostics),
    ?assertMatch({beam_lib, _}, Reason).

malformed_file_diagnostic_test() ->
    with_temp_dir(fun(Dir) ->
        Path = filename:join(Dir, "malformed.beam"),
        ok = file:write_file(Path, <<"this is not a BEAM file">>),
        {error, #{errors := [Diagnostic]}} = ides_static_beam:load_beams([Path]),
        ?assertEqual(error, maps:get(severity, Diagnostic)),
        ?assertEqual(Path, maps:get(source, Diagnostic)),
        ?assertMatch({beam_lib, _}, maps:get(reason, Diagnostic))
    end).

malformed_binary_diagnostic_test() ->
    {error, #{errors := [Diagnostic]}} = ides_static_beam:load_beams([<<"not a BEAM">>]),
    ?assertEqual(binary_beam, maps:get(source, Diagnostic)),
    ?assertEqual(error, maps:get(severity, Diagnostic)).

partial_load_preserves_good_beam_and_error_test() ->
    Beam = compile_test_beam(test_partial_sup, supervisor_source(test_partial_sup)),
    {ok, BeamMap, Diagnostics} = ides_static_beam:load_beams([
        Beam,
        "/definitely/nonexistent/ides/partial.beam"
    ]),
    ?assert(maps:is_key(test_partial_sup, BeamMap)),
    ?assertMatch([_], maps:get(errors, Diagnostics)).

empty_input_test() ->
    ?assertEqual(
        {ok, #{}, #{errors => [], warnings => []}},
        ides_static_beam:load_beams([])
    ).
