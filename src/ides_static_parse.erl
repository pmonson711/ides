-module(ides_static_parse).

-moduledoc """
Static analysis of supervisor `init/1` functions from BEAM abstract code.

## Recognized patterns

The parser handles the most common OTP supervisor patterns:

- **Literal SupFlags map** — `#{strategy => one_for_one, intensity => 3, period => 10}`
- **Variable-bound SupFlags** — `SupFlags = #{...}` followed by `{ok, {SupFlags, Children}}`
- **Literal child spec list** —
  `[#{id => w1, start => {M,F,A}, restart => permanent, type => worker}]`
- **Variable-bound child specs** — `ChildSpec = #{...}, {ok, {SupFlags, [ChildSpec]}}`
- **Variable-bound children list** — `Children = [...], {ok, {SupFlags, Children}}`
- **Legacy tuple flags and child specs**.

Omitted supervisor flags use the OTP defaults `one_for_one`, `1`, and `5`.
Omitted child `restart` and `type` fields default to `permanent` and `worker`.
Child `id` and `start` fields are required.

## Unrecognized patterns (return errors)

These patterns cannot be analyzed statically and produce `{error, Reason}`:

- **Dynamic SupFlags** — strategy/intensity/period derived from function calls or
  `application:get_env` at runtime
- **Dynamic children** — child specs built from function calls, list comprehensions
  over runtime data, or `ets` lookups
- **Conditional children** — `if`/`case` expressions in the return value selecting
  between different child spec lists
- **MFA dispatch** — `apply(M, F, A)` patterns or dynamic module names
- **No abstract code** — BEAM file compiled without `debug_info`

The parser never turns an unsupported expression into an empty child list or a
fabricated worker.

## Error handling

`parse_init/1` returns `{ok, SupFlags, [ChildSpec]}` on success, or
`{error, Reason}` on failure. Callers should handle the error case.
""".

-export([parse_init/1]).

-type sup_flags() :: #{
    strategy := ides:supervisor_strategy(),
    intensity := non_neg_integer(),
    period := non_neg_integer()
}.

-type child_spec() :: #{
    id := term(),
    start := {module(), atom(), [term()]},
    restart := ides:child_restart_type(),
    type := worker | supervisor
}.

-export_type([sup_flags/0, child_spec/0]).

-doc "Parse init/1 function from beam_info, extracting SupFlags and ChildSpecs.".
-spec parse_init(map()) -> {ok, sup_flags(), [child_spec()]} | {error, term()}.
parse_init(Info) ->
    try do_parse_init(Info) of
        Result -> Result
    catch
        Class:Reason ->
            {error, {parse_exception, Class, Reason}}
    end.

do_parse_init(#{abstract_code := Abstr}) when is_list(Abstr) ->
    case find_init_function(Abstr) of
        {ok, Clause} -> parse_init_clause(Clause);
        {error, _} = Error -> Error
    end;
do_parse_init(#{abstract_code := Abstr}) ->
    {error, {unsupported_abstract_code, Abstr}};
do_parse_init(#{abstract_code_error := Reason}) ->
    {error, Reason};
do_parse_init(_) ->
    {error, no_abstract_code}.

find_init_function(Abstr) ->
    case [F || {function, _, init, 1, _} = F <- Abstr] of
        [{function, _, _, _, [Clause]}] ->
            {ok, Clause};
        [{function, Line, _, _, Clauses}] ->
            {error, {unsupported_init_clauses, Line, length(Clauses)}};
        [] ->
            {error, no_init_function};
        Functions ->
            {error, {multiple_init_functions, length(Functions)}}
    end.

parse_init_clause({clause, _Line, _Args, [], Body}) when Body =/= [] ->
    ReturnExpr = lists:last(Body),
    case ReturnExpr of
        {tuple, _, [{atom, _, ok}, {tuple, _, [SupFlagsExpr, ChildrenExpr]}]} ->
            case resolve_sup_flags(SupFlagsExpr, Body, []) of
                {ok, SupFlags} ->
                    case resolve_children(ChildrenExpr, Body, []) of
                        {ok, Children} -> {ok, SupFlags, Children};
                        {error, _} = Error -> Error
                    end;
                {error, _} = Error ->
                    Error
            end;
        {call, _, _, _} = Expr ->
            {error, {dynamic_return, Expr}};
        {'case', _, _, _} = Expr ->
            {error, {conditional_return, Expr}};
        {'if', _, _} = Expr ->
            {error, {conditional_return, Expr}};
        _ ->
            {error, {unexpected_return, ReturnExpr}}
    end;
parse_init_clause({clause, Line, _Args, _Guards, _Body}) ->
    {error, {unsupported_init_clause, Line}};
parse_init_clause(Other) ->
    {error, {invalid_init_clause, Other}}.

resolve_sup_flags({map, _, Fields}, Body, Seen) ->
    resolve_sup_flag_map(Fields, Body, Seen);
resolve_sup_flags({tuple, _, [StrategyExpr, IntensityExpr, PeriodExpr]}, Body, Seen) ->
    case resolve_strategy(StrategyExpr, Body, Seen) of
        {ok, Strategy} ->
            case resolve_non_neg_integer(IntensityExpr, intensity, Body, Seen) of
                {ok, Intensity} ->
                    case resolve_non_neg_integer(PeriodExpr, period, Body, Seen) of
                        {ok, Period} ->
                            {ok, #{
                                strategy => Strategy,
                                intensity => Intensity,
                                period => Period
                            }};
                        {error, _} = Error ->
                            Error
                    end;
                {error, _} = Error ->
                    Error
            end;
        {error, _} = Error ->
            Error
    end;
resolve_sup_flags({var, _, Name}, Body, Seen) ->
    resolve_bound(Name, Body, Seen, fun resolve_sup_flags/3);
resolve_sup_flags(Other, _Body, _Seen) ->
    {error, {dynamic_sup_flags, Other}}.

resolve_sup_flag_map(Fields, Body, Seen) ->
    case has_dynamic_map_field(Fields) of
        true ->
            {error, {dynamic_sup_flags, {dynamic_map_fields, Fields}}};
        false ->
            resolve_literal_sup_flag_map(Fields, Body, Seen)
    end.

resolve_literal_sup_flag_map(Fields, Body, Seen) ->
    case resolve_strategy(map_field(Fields, strategy), Body, Seen) of
        {ok, Strategy} ->
            IntensityExpr = map_field(Fields, intensity, {integer, 0, 1}),
            case resolve_non_neg_integer(IntensityExpr, intensity, Body, Seen) of
                {ok, Intensity} ->
                    PeriodExpr = map_field(Fields, period, {integer, 0, 5}),
                    case resolve_non_neg_integer(PeriodExpr, period, Body, Seen) of
                        {ok, Period} ->
                            {ok, #{
                                strategy => Strategy,
                                intensity => Intensity,
                                period => Period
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

has_dynamic_map_field(Fields) when is_list(Fields) ->
    lists:any(
        fun
            ({map_field_assoc, _, {atom, _, _}, _}) -> false;
            (_) -> true
        end,
        Fields
    );
has_dynamic_map_field(_) ->
    true.

map_field(Fields, Key) ->
    map_field(Fields, Key, missing).

map_field(Fields, Key, Default) ->
    Values = [
        Value
     || {map_field_assoc, _, {atom, _, Field}, Value} <- Fields,
        Field =:= Key
    ],
    case Values of
        [] -> Default;
        [Value] -> Value;
        _ -> {duplicate_field, Key}
    end.

resolve_strategy(missing, _Body, _Seen) ->
    {ok, one_for_one};
resolve_strategy({atom, _, Strategy}, _Body, _Seen) ->
    case lists:member(Strategy, [one_for_one, one_for_all, rest_for_one, simple_one_for_one]) of
        true -> {ok, Strategy};
        false -> {error, {invalid_sup_flag, strategy, Strategy}}
    end;
resolve_strategy({duplicate_field, strategy}, _Body, _Seen) ->
    {error, {duplicate_sup_flag, strategy}};
resolve_strategy({var, _, Name}, Body, Seen) ->
    resolve_bound(Name, Body, Seen, fun resolve_strategy/3);
resolve_strategy(Expr, _Body, _Seen) ->
    {error, {dynamic_sup_flag, strategy, Expr}}.

resolve_non_neg_integer({integer, _, Value}, _Field, _Body, _Seen) when Value >= 0 ->
    {ok, Value};
resolve_non_neg_integer({integer, _, Value}, Field, _Body, _Seen) ->
    {error, {invalid_sup_flag, Field, Value}};
resolve_non_neg_integer({duplicate_field, Field}, Field, _Body, _Seen) ->
    {error, {duplicate_sup_flag, Field}};
resolve_non_neg_integer({var, _, Name}, Field, Body, Seen) ->
    Resolver = fun(Expr, NextBody, NextSeen) ->
        resolve_non_neg_integer(Expr, Field, NextBody, NextSeen)
    end,
    resolve_bound(Name, Body, Seen, Resolver);
resolve_non_neg_integer(Expr, Field, _Body, _Seen) ->
    {error, {dynamic_sup_flag, Field, Expr}}.

resolve_children({cons, _, Head, Tail}, Body, Seen) ->
    case resolve_child_head(Head, Body, Seen) of
        {ok, Child} ->
            case resolve_children(Tail, Body, Seen) of
                {ok, Children} -> {ok, [Child | Children]};
                {error, _} = Error -> Error
            end;
        {error, _} = Error ->
            Error
    end;
resolve_children({nil, _}, _Body, _Seen) ->
    {ok, []};
resolve_children({var, _, Name}, Body, Seen) ->
    resolve_bound(Name, Body, Seen, fun resolve_children/3);
resolve_children({lc, _, _, _} = Expr, _Body, _Seen) ->
    {error, {dynamic_children, Expr}};
resolve_children({call, _, _, _} = Expr, _Body, _Seen) ->
    {error, {dynamic_children, Expr}};
resolve_children({'case', _, _, _} = Expr, _Body, _Seen) ->
    {error, {conditional_children, Expr}};
resolve_children({'if', _, _} = Expr, _Body, _Seen) ->
    {error, {conditional_children, Expr}};
resolve_children(Other, _Body, _Seen) ->
    {error, {unsupported_children, Other}}.

resolve_child_head({var, _, Name}, Body, Seen) ->
    resolve_bound(Name, Body, Seen, fun resolve_child_head/3);
resolve_child_head({call, _, _, _} = Expr, _Body, _Seen) ->
    {error, {dynamic_child_spec, Expr}};
resolve_child_head({'case', _, _, _} = Expr, _Body, _Seen) ->
    {error, {conditional_child_spec, Expr}};
resolve_child_head({'if', _, _} = Expr, _Body, _Seen) ->
    {error, {conditional_child_spec, Expr}};
resolve_child_head(Expr, _Body, _Seen) ->
    parse_child_spec(Expr).

parse_child_spec({map, _, Fields}) ->
    case has_dynamic_map_field(Fields) of
        true -> {error, {dynamic_child_spec, {dynamic_map_fields, Fields}}};
        false -> parse_literal_child_map(Fields)
    end;
parse_child_spec({tuple, _, [Id, Start, Restart, _Shutdown, Type, _Modules]}) ->
    parse_tuple_child_id(Id, Start, Restart, Type);
parse_child_spec({call, _, _, _} = Expr) ->
    {error, {dynamic_child_spec, Expr}};
parse_child_spec(Other) ->
    {error, {unsupported_child_spec, Other}}.

parse_tuple_child_id(Id, Start, Restart, Type) ->
    case parse_child_id(Id) of
        {ok, ParsedId} -> parse_tuple_child_start(ParsedId, Start, Restart, Type);
        {error, _} = Error -> Error
    end.

parse_tuple_child_start(Id, Start, Restart, Type) ->
    case parse_start(Start) of
        {ok, ParsedStart} -> parse_tuple_child_restart(Id, ParsedStart, Restart, Type);
        {error, _} = Error -> Error
    end.

parse_tuple_child_restart(Id, Start, Restart, Type) ->
    case parse_restart(Restart) of
        {ok, ParsedRestart} -> parse_tuple_child_type(Id, Start, ParsedRestart, Type);
        {error, _} = Error -> Error
    end.

parse_tuple_child_type(Id, Start, Restart, Type) ->
    case parse_type(Type) of
        {ok, ParsedType} ->
            {ok, #{id => Id, start => Start, restart => Restart, type => ParsedType}};
        {error, _} = Error ->
            Error
    end.

parse_literal_child_map(Fields) ->
    case map_field(Fields, id, missing) of
        missing ->
            {error, {missing_child_field, id}};
        {duplicate_field, id} ->
            {error, {duplicate_child_field, id}};
        IdExpr ->
            case parse_child_id(IdExpr) of
                {ok, Id} ->
                    case map_field(Fields, start, missing) of
                        missing -> {error, {missing_child_field, start}};
                        {duplicate_field, start} -> {error, {duplicate_child_field, start}};
                        StartExpr -> parse_child_map_after_id(Fields, Id, StartExpr)
                    end;
                {error, _} = Error ->
                    Error
            end
    end.

parse_child_map_after_id(Fields, Id, StartExpr) ->
    case parse_start(StartExpr) of
        {ok, Start} ->
            RestartExpr = map_field(Fields, restart, {atom, 0, permanent}),
            case parse_restart_with_variables(RestartExpr, Fields) of
                {ok, Restart} ->
                    TypeExpr = map_field(Fields, type, {atom, 0, worker}),
                    case parse_type_with_variables(TypeExpr, Fields) of
                        {ok, Type} ->
                            {ok, #{
                                id => Id,
                                start => Start,
                                restart => Restart,
                                type => Type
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

%% Restart and type are normally literals. A variable here is deliberately not
%% guessed: map construction has no enclosing Body available at this layer.
parse_restart_with_variables({var, _, _} = Expr, _Fields) ->
    {error, {dynamic_child_field, restart, Expr}};
parse_restart_with_variables({duplicate_field, restart}, _Fields) ->
    {error, {duplicate_child_field, restart}};
parse_restart_with_variables(Expr, _Fields) ->
    parse_restart(Expr).

parse_type_with_variables({var, _, _} = Expr, _Fields) ->
    {error, {dynamic_child_field, type, Expr}};
parse_type_with_variables({duplicate_field, type}, _Fields) ->
    {error, {duplicate_child_field, type}};
parse_type_with_variables(Expr, _Fields) ->
    parse_type(Expr).

parse_child_id({atom, _, Id}) ->
    {ok, Id};
parse_child_id({var, _, _} = Expr) ->
    {error, {dynamic_child_field, id, Expr}};
parse_child_id({call, _, _, _} = Expr) ->
    {error, {dynamic_child_field, id, Expr}};
parse_child_id(Expr) ->
    try erl_parse:normalise(Expr) of
        Id -> {ok, Id}
    catch
        _:_ -> {error, {invalid_child_field, id, Expr}}
    end.

parse_start({tuple, _, [{atom, _, M}, {atom, _, F}, ArgsExpr]}) ->
    try erl_parse:normalise(ArgsExpr) of
        Args when is_list(Args) -> {ok, {M, F, Args}};
        Args -> {error, {invalid_child_field, start, Args}}
    catch
        _:_ -> {error, {dynamic_child_field, start, ArgsExpr}}
    end;
parse_start({var, _, _} = Expr) ->
    {error, {dynamic_child_field, start, Expr}};
parse_start(Expr) ->
    {error, {invalid_child_field, start, Expr}}.

parse_restart({atom, _, Restart}) when
    Restart =:= permanent; Restart =:= transient; Restart =:= temporary
->
    {ok, Restart};
parse_restart({atom, _, Restart}) ->
    {error, {invalid_child_field, restart, Restart}};
parse_restart(Expr) ->
    {error, {dynamic_child_field, restart, Expr}}.

parse_type({atom, _, worker}) -> {ok, worker};
parse_type({atom, _, supervisor}) -> {ok, supervisor};
parse_type({atom, _, Type}) -> {error, {invalid_child_field, type, Type}};
parse_type(Expr) -> {error, {dynamic_child_field, type, Expr}}.

resolve_bound(Name, Body, Seen, Resolver) ->
    case lists:member(Name, Seen) of
        true ->
            {error, {cyclic_variable, Name}};
        false ->
            case find_match(Name, Body) of
                {ok, Value} -> Resolver(Value, Body, [Name | Seen]);
                error -> {error, {unbound_variable, Name}};
                {error, _} = Error -> Error
            end
    end.

find_match(Name, [{match, _, {var, _, Name}, Value} | _]) ->
    {ok, Value};
find_match(Name, [_ | Rest]) ->
    find_match(Name, Rest);
find_match(_Name, []) ->
    error;
find_match(_Name, Other) ->
    {error, {invalid_function_body, Other}}.
