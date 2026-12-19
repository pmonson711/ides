-module(ides_static_beam).

-export([load_beams/1, is_supervisor/1]).

-type beam_input() :: file:filename() | binary().
-type beam_source() :: file:filename() | binary_beam | {binary_beam, module()}.

-type beam_info() :: #{
    module := module(),
    attributes := [{atom(), term()}],
    exports := [{atom(), arity()}],
    source => beam_source(),
    abstract_code => abstr(),
    abstract_code_error => term()
}.

-type abstr() :: [term()].

-type diagnostic() :: #{
    severity := error | warning,
    stage := load,
    source := beam_source(),
    module => module(),
    reason := term()
}.

-type diagnostics() :: #{
    errors := [diagnostic()],
    warnings := [diagnostic()]
}.

-export_type([beam_info/0, beam_input/0, diagnostic/0, diagnostics/0]).

-doc "Return true if the module declares `-behaviour(supervisor)`.".
-spec is_supervisor(beam_info()) -> boolean().
is_supervisor(#{attributes := Attrs}) when is_list(Attrs) ->
    lists:any(
        fun
            ({behaviour, Behaviours}) when is_list(Behaviours) ->
                lists:member(supervisor, Behaviours);
            ({behaviour, supervisor}) ->
                true;
            (_) ->
                false
        end,
        Attrs
    );
is_supervisor(_) ->
    false.

-doc """
Load BEAM files (or in-memory BEAM binaries) and index metadata by module.

Every input is accounted for. If at least one input loads, the result is
`{ok, BeamMap, Diagnostics}`; partial failures are present in `Diagnostics`.
If every non-empty input fails, the result is `{error, Diagnostics}`. Missing
or unsupported abstract code is a warning because attributes and exports can
still be useful to callers.
""".
-spec load_beams([beam_input()]) ->
    {ok, #{module() => beam_info()}, diagnostics()} | {error, diagnostics()}.
load_beams(Paths) when is_list(Paths) ->
    {BeamMap, Errors, Warnings, Loaded, Failed} = lists:foldl(
        fun load_result/2,
        {#{}, [], [], 0, 0},
        Paths
    ),
    Diagnostics = #{errors => Errors, warnings => Warnings},
    case {Loaded, Failed} of
        {0, Failed} when Failed > 0 -> {error, Diagnostics};
        _ -> {ok, BeamMap, Diagnostics}
    end.

load_result(Path, {BeamMap, Errors, Warnings, Loaded, Failed}) ->
    case load_beam(Path) of
        {ok, Module, Info, NewWarnings} ->
            case maps:is_key(Module, BeamMap) of
                true ->
                    Duplicate = diagnostic(
                        warning,
                        maps:get(source, Info),
                        Module,
                        {duplicate_module, Module}
                    ),
                    {BeamMap, Errors, Warnings ++ NewWarnings ++ [Duplicate], Loaded + 1, Failed};
                false ->
                    {
                        BeamMap#{Module => Info},
                        Errors,
                        Warnings ++ NewWarnings,
                        Loaded + 1,
                        Failed
                    }
            end;
        {error, Diagnostic} ->
            {BeamMap, Errors ++ [Diagnostic], Warnings, Loaded, Failed + 1}
    end.

-spec load_beam(beam_input()) ->
    {ok, module(), beam_info(), [diagnostic()]} | {error, diagnostic()}.
load_beam(Path) ->
    Source = input_source(Path),
    try read_beam_chunks(Path) of
        {ok, {Module, Chunks}} when is_atom(Module), is_list(Chunks) ->
            Attrs = get_attributes(Chunks),
            Exports = get_exports(Chunks),
            ResolvedSource = resolved_source(Source, Module),
            Info0 = #{
                module => Module,
                attributes => Attrs,
                exports => Exports,
                source => ResolvedSource
            },
            {Info, Warnings} =
                case extract_abstract_code(Chunks) of
                    {ok, Code} ->
                        {Info0#{abstract_code => Code}, []};
                    {error, Reason} ->
                        Warning = diagnostic(warning, ResolvedSource, Module, Reason),
                        {Info0#{abstract_code_error => Reason}, [Warning]}
                end,
            {ok, Module, Info, Warnings};
        {error, beam_lib, Reason} ->
            {error, diagnostic(error, Source, undefined, {beam_lib, Reason})};
        Other ->
            {error, diagnostic(error, Source, undefined, {unexpected_beam_lib_result, Other})}
    catch
        Class:Reason ->
            {error, diagnostic(error, Source, undefined, {loader_exception, Class, Reason})}
    end.

read_beam_chunks(Path) ->
    case beam_lib:chunks(Path, [attributes, exports, abstract_code, debug_info]) of
        {error, beam_lib, Reason} = Error ->
            case is_missing_chunk(Reason) of
                true -> beam_lib:chunks(Path, [attributes, exports, abstract_code]);
                false -> Error
            end;
        Result ->
            Result
    end.

is_missing_chunk(Reason) when is_tuple(Reason), tuple_size(Reason) > 0 ->
    element(1, Reason) =:= missing_chunk;
is_missing_chunk(_) ->
    false.

input_source(<<"FOR1", _/binary>>) ->
    binary_beam;
input_source(Input) when is_binary(Input) ->
    try file:read_file_info(Input) of
        {ok, _} ->
            Input;
        {error, _} ->
            case filename:extension(Input) of
                <<".beam">> -> Input;
                _ -> binary_beam
            end
    catch
        _:_ -> binary_beam
    end;
input_source(Input) ->
    Input.

resolved_source(binary_beam, Module) -> {binary_beam, Module};
resolved_source(Source, _Module) -> Source.

diagnostic(Severity, Source, Module, Reason) ->
    Base = #{severity => Severity, stage => load, source => Source, reason => Reason},
    case Module of
        undefined -> Base;
        _ -> Base#{module => Module}
    end.

-spec get_attributes([tuple()]) -> [{atom(), term()}].
get_attributes(Chunks) ->
    case lists:keyfind(attributes, 1, Chunks) of
        {attributes, Attrs} when is_list(Attrs) -> normalize_attributes(Attrs);
        _ -> []
    end.

normalize_attributes([{Name, _} = Attr | Rest]) when is_atom(Name) ->
    [Attr | normalize_attributes(Rest)];
normalize_attributes([_Invalid | Rest]) ->
    normalize_attributes(Rest);
normalize_attributes([]) ->
    [].

-spec get_exports([tuple()]) -> [{atom(), arity()}].
get_exports(Chunks) ->
    case lists:keyfind(exports, 1, Chunks) of
        {exports, Exports} when is_list(Exports) -> normalize_exports(Exports);
        _ -> []
    end.

normalize_exports([{Name, Arity} = Export | Rest]) when
    is_atom(Name), is_integer(Arity), Arity >= 0
->
    [Export | normalize_exports(Rest)];
normalize_exports([_Invalid | Rest]) ->
    normalize_exports(Rest);
normalize_exports([]) ->
    [].

-spec extract_abstract_code([tuple()]) -> {ok, abstr()} | {error, term()}.
extract_abstract_code(Chunks) ->
    case lists:keyfind(abstract_code, 1, Chunks) of
        {abstract_code, {raw_abstract_v1, Code}} when is_list(Code) ->
            {ok, Code};
        {abstract_code, Code} when is_list(Code) ->
            {ok, Code};
        {abstract_code, no_abstract_code} ->
            extract_debug_abstract_code(Chunks);
        {abstract_code, Other} ->
            case extract_debug_abstract_code(Chunks) of
                {error, no_debug_info} -> {error, {unsupported_abstract_code, Other}};
                Result -> Result
            end;
        false ->
            extract_debug_abstract_code(Chunks)
    end.

extract_debug_abstract_code(Chunks) ->
    case lists:keyfind(debug_info, 1, Chunks) of
        {debug_info, no_debug_info} ->
            {error, no_debug_info};
        {debug_info, none} ->
            {error, no_debug_info};
        {debug_info, {debug_info_v1, _Backend, Metadata}} ->
            metadata_abstract_code(Metadata);
        {debug_info, {erl_abstract_code, Forms}} ->
            decode_abstract_code(Forms);
        {debug_info, {_Backend, Metadata}} ->
            metadata_abstract_code(Metadata);
        {debug_info, Metadata} ->
            metadata_abstract_code(Metadata);
        false ->
            {error, no_debug_info}
    end.

metadata_abstract_code({none, _Options}) ->
    {error, no_debug_info};
metadata_abstract_code({no_debug_info, _Options}) ->
    {error, no_debug_info};
metadata_abstract_code(#{abstract_code := Code}) ->
    decode_abstract_code(Code);
metadata_abstract_code(Metadata) when is_map(Metadata) ->
    {error, {unsupported_debug_info, Metadata}};
metadata_abstract_code({raw_abstract_v1, _Code} = Code) ->
    decode_abstract_code(Code);
metadata_abstract_code({erl_abstract_code, Code}) ->
    decode_abstract_code(Code);
metadata_abstract_code(Metadata) when is_list(Metadata) ->
    case lists:keyfind(abstract_code, 1, Metadata) of
        {abstract_code, Code} -> decode_abstract_code(Code);
        false -> {error, {unsupported_debug_info, Metadata}}
    end;
metadata_abstract_code(Metadata) ->
    {error, {unsupported_debug_info, Metadata}}.

decode_abstract_code({raw_abstract_v1, Code}) when is_list(Code) ->
    {ok, Code};
decode_abstract_code(Code) when is_list(Code) ->
    {ok, Code};
decode_abstract_code(Code) ->
    {error, {unsupported_abstract_code, Code}}.
