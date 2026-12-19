-module(ides_cli).

-moduledoc "Command-line escript for printing static ides supervision trees "
"from rebar3 project BEAM files.".

-export([main/1, run/1]).

-doc "Escript entry point.".
-spec main([string()]) -> no_return().
main(Args) ->
    case run(Args) of
        {ok, Out} ->
            io:put_chars(Out),
            halt(0);
        {error, Out, Code} ->
            io:put_chars(standard_error, Out),
            halt(Code)
    end.

-doc """
Run the CLI, returning the output and an implied exit code so the logic is testable.

Returns `{ok, iolist()}` for exit 0, or `{error, iolist(), Code}` where the iolist
goes to stderr and Code is `1` (runtime) or `2` (usage). `--warnings` includes
non-fatal loader/parser diagnostics. A module target selects every instance;
a child ID or slash-separated tree path selects one exact node.
""".
-spec run([string()]) -> {ok, iolist()} | {error, iolist(), 1 | 2}.
run(Args) ->
    case parse_args(Args) of
        help ->
            {ok, usage_text()};
        {error, Msg} ->
            {error, ["ides: ", Msg, "\n", usage_text()], 2};
        {ok, Opts} ->
            case execute(Opts) of
                {ok, Out} -> {ok, Out};
                {error, Msg} -> {error, ["ides: ", Msg, "\n"], 1}
            end
    end.

execute(#{project := Project} = Opts) ->
    Deps = maps:get(deps, Opts, false),
    case discover_ebins(Project, Deps) of
        {ok, Beams} ->
            case ides_static:supervisor_tree(Beams) of
                {ok, #{tree := _Tree, warnings := Warnings} = T} ->
                    Errors = maps:get(errors, T, []),
                    case render_tree(Opts, T) of
                        {ok, TreeOut} ->
                            DiagnosticsOut = maybe_diagnostics(Opts, Errors, Warnings),
                            {ok, [TreeOut, DiagnosticsOut]};
                        {error, Msg} ->
                            {error, Msg}
                    end;
                {error, Failure} ->
                    {error, format_failure(Failure, Opts)}
            end;
        {error, Msg} ->
            {error, Msg}
    end.

render_tree(#{target := Target}, T) when Target =/= undefined ->
    case ides_static:find_by_target(Target, T) of
        {ok, Selector} ->
            {ok, ides_static:format(Selector, T)};
        {error, not_found} ->
            {error, "target '" ++ Target ++ "' not found"};
        {error, {ambiguous_target, _}} ->
            {
                error,
                "target '" ++ Target ++ "' is ambiguous; use a slash-separated tree path"
            }
    end;
render_tree(_Opts, T) ->
    {ok, ides_static:format_tree(T)}.

maybe_diagnostics(#{warnings := true}, Errors, Warnings) ->
    [format_diagnostic(D) || D <- Errors ++ Warnings];
maybe_diagnostics(_Opts, _Errors, _Warnings) ->
    "".

format_failure(#{errors := Errors} = Failure, Opts) ->
    Reason = maps:get(reason, Failure, static_analysis_failed),
    Warnings = maps:get(warnings, Failure, []),
    WarningOut =
        case maps:get(warnings, Opts, false) of
            true -> [format_diagnostic(D) || D <- Warnings];
            false -> ""
        end,
    [
        "static analysis failed (",
        format_reason(Reason),
        ")\n",
        [format_diagnostic(D) || D <- Errors],
        WarningOut
    ].

format_diagnostic(#{severity := Severity, reason := Reason} = Diagnostic) ->
    [
        "ides: ",
        atom_to_list(Severity),
        ": ",
        diagnostic_location(Diagnostic),
        format_reason(Reason),
        "\n"
    ];
format_diagnostic({dynamic_child_spec, M}) ->
    io_lib:format("ides: warning: dynamic child spec: ~p~n", [M]);
format_diagnostic({unresolvable_module, M}) ->
    io_lib:format("ides: warning: unresolvable module: ~p~n", [M]);
format_diagnostic({missing_behaviour, M}) ->
    io_lib:format("ides: warning: missing behaviour: ~p~n", [M]);
format_diagnostic({unknown_children, M}) ->
    io_lib:format("ides: warning: children unknown: ~p~n", [M]);
format_diagnostic({unparseable_supervisor, M, Reason}) ->
    io_lib:format("ides: warning: unparseable supervisor ~p: ~s~n", [M, format_reason(Reason)]);
format_diagnostic({cyclic_supervisor, Path}) ->
    io_lib:format("ides: warning: cyclic supervisor reference: ~p~n", [Path]);
format_diagnostic(Other) ->
    io_lib:format("ides: error: ~s~n", [format_reason(Other)]).

diagnostic_location(Diagnostic) ->
    Source =
        case maps:find(source, Diagnostic) of
            {ok, Value} -> [format_source(Value), ": "];
            error -> ""
        end,
    Module =
        case maps:find(module, Diagnostic) of
            {ok, M} when Source =:= "" -> io_lib:format("~p: ", [M]);
            {ok, M} -> io_lib:format("module ~p: ", [M]);
            error -> ""
        end,
    Stage =
        case maps:find(stage, Diagnostic) of
            {ok, load} -> "loading: ";
            {ok, parse} -> "parsing: ";
            {ok, graph} -> "building graph: ";
            error -> ""
        end,
    [Source, Module, Stage].

format_source(binary_beam) ->
    "<binary BEAM>";
format_source({binary_beam, Module}) ->
    lists:flatten(io_lib:format("<binary BEAM ~p>", [Module]));
format_source(Source) when is_binary(Source) ->
    unicode:characters_to_list(Source);
format_source(Source) when is_list(Source) ->
    case io_lib:printable_unicode_list(Source) of
        true -> Source;
        false -> lists:flatten(io_lib:format("~p", [Source]))
    end;
format_source(Source) ->
    lists:flatten(io_lib:format("~p", [Source])).

discover_ebins(Project, Deps) ->
    AppSrcFiles = filelib:wildcard(filename:join([Project, "src", "*.app.src"])),
    case AppSrcFiles of
        [] ->
            {error, "no src/*.app.src found (not a rebar3 app?)"};
        [AppSrc] ->
            App = filename:basename(AppSrc, ".app.src"),
            BuildLib = filename:join([Project, "_build", "default", "lib"]),
            case filelib:is_dir(BuildLib) of
                false ->
                    {error, "no _build directory; run `rebar3 compile` first"};
                true ->
                    EbinDirs =
                        case Deps of
                            true ->
                                filelib:wildcard(
                                    filename:join(filename:join(BuildLib, "*"), "ebin")
                                );
                            false ->
                                [filename:join(filename:join(BuildLib, App), "ebin")]
                        end,
                    Beams = lists:append(
                        [filelib:wildcard(filename:join(E, "*.beam")) || E <- EbinDirs]
                    ),
                    case Beams of
                        [] -> {error, "no .beam files found; run `rebar3 compile` first"};
                        _ -> {ok, lists:sort(Beams)}
                    end
            end;
        _Multiple ->
            {error, "multiple src/*.app.src files found; only single-app projects are supported"}
    end.

parse_args(Args) ->
    parse_args(Args, #{deps => false, warnings => false, target => undefined}, undefined).

parse_args([], Opts, Project) ->
    case Project of
        undefined -> {error, "missing <project-path>"};
        _ -> {ok, Opts#{project => Project}}
    end;
parse_args(["--help" | _], _Opts, _Project) ->
    help;
parse_args(["-h" | _], _Opts, _Project) ->
    help;
parse_args(["--deps" | Rest], Opts, Project) ->
    parse_args(Rest, Opts#{deps => true}, Project);
parse_args(["--warnings" | Rest], Opts, Project) ->
    parse_args(Rest, Opts#{warnings => true}, Project);
parse_args(["--target", Target | Rest], Opts, Project) ->
    parse_args(Rest, Opts#{target => Target}, Project);
parse_args(["--target"], _Opts, _Project) ->
    {error, "missing value for --target"};
parse_args([["--" | _] = Flag | _], _Opts, _Project) ->
    {error, "unknown option: " ++ Flag};
parse_args([["-" | _] = Flag | _], _Opts, _Project) ->
    {error, "unknown option: " ++ Flag};
parse_args([Arg | Rest], Opts, undefined) ->
    parse_args(Rest, Opts, Arg);
parse_args([_ | _], _Opts, _Project) ->
    {error, "too many arguments"}.

usage_text() ->
    "usage: ides <project-path> [--deps] [--warnings] [--target T] [--help|-h]\n".

format_reason(Reason) ->
    lists:flatten(io_lib:format("~p", [Reason])).
