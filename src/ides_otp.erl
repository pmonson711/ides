-module(ides_otp).

-moduledoc """
Small, defensive adapters for OTP supervisor APIs and state.

The supervisor state record is private OTP implementation details.  The
OTP 27 and OTP 28 layouts share the fields used here: strategy and children
are elements 3 and 4, and intensity, period, and restart timestamps are
elements 6, 7, and 8.  Every field is validated before it is used; callers
receive an error instead of a made-up policy when the layout is not known.
""".

-export([
    active_restarts/3,
    child_spec/2,
    child_spec/3,
    is_supervisor/1,
    ordered_children/2,
    supervisor_state/1,
    which_children/1
]).

-export_type([child_spec/0, child_tuple/0, live_child_tuple/0, state_info/0]).

-type child_tuple() ::
    {
        Id :: term(),
        Child :: pid() | restarting | undefined,
        Type :: worker | supervisor,
        Modules :: [module()] | dynamic
    }.

-type live_child_tuple() ::
    {
        Id :: term(),
        Child :: pid(),
        Type :: worker | supervisor,
        Modules :: [module()] | dynamic
    }.

-type child_spec() :: #{
    id := term(),
    start := term(),
    restart := ides_family:child_restart_type(),
    shutdown := brutal_kill | timeout(),
    type := worker | supervisor,
    modules := [module()] | dynamic,
    significant => boolean()
}.

-type state_info() :: #{
    strategy := ides_family:supervisor_strategy(),
    intensity := non_neg_integer(),
    period := pos_integer(),
    restarts := [integer()],
    start_order := [term()],
    dynamic_spec => child_spec()
}.

-doc "Return whether Pid is a live process running the OTP supervisor behaviour.".
-spec is_supervisor(Pid :: term()) -> boolean().
is_supervisor(Pid) when is_pid(Pid) ->
    case erlang:process_info(Pid, [initial_call, dictionary]) of
        [{initial_call, InitialCall}, {dictionary, Dictionary}] ->
            is_supervisor_initial_call(InitialCall) orelse
                is_supervisor_initial_call(proplists:get_value('$initial_call', Dictionary));
        [{dictionary, Dictionary}, {initial_call, InitialCall}] ->
            is_supervisor_initial_call(InitialCall) orelse
                is_supervisor_initial_call(proplists:get_value('$initial_call', Dictionary));
        _ ->
            false
    end;
is_supervisor(_) ->
    false.

-spec is_supervisor_initial_call(term()) -> boolean().
is_supervisor_initial_call({supervisor, _, 1}) -> true;
is_supervisor_initial_call(_) -> false.

-doc "Read and validate the OTP 27/28 supervisor state fields used by ides.".
-spec supervisor_state(SupPid :: pid()) -> {ok, state_info()} | {error, term()}.
supervisor_state(SupPid) when is_pid(SupPid) ->
    case ensure_supervisor(SupPid) of
        ok when SupPid =:= self() ->
            {error, calling_self};
        ok ->
            try sys:get_state(SupPid) of
                State -> decode_state(State)
            catch
                Class:Reason ->
                    {error, call_reason(SupPid, Class, Reason)}
            end;
        {error, _} = Error ->
            Error
    end;
supervisor_state(_) ->
    {error, not_a_pid}.

-spec decode_state(term()) -> {ok, state_info()} | {error, term()}.
decode_state(State) when is_tuple(State), tuple_size(State) >= 12, element(1, State) =:= state ->
    decode_state_fields(
        element(3, State),
        element(4, State),
        element(6, State),
        element(7, State),
        element(8, State)
    );
decode_state(_) ->
    {error, unsupported_supervisor_state}.

decode_state_fields(Strategy, Children, Intensity, Period, Restarts) ->
    decode_state_strategy(Strategy, Children, Intensity, Period, Restarts).

decode_state_strategy(one_for_one, Children, Intensity, Period, Restarts) ->
    decode_valid_state(one_for_one, Children, Intensity, Period, Restarts);
decode_state_strategy(one_for_all, Children, Intensity, Period, Restarts) ->
    decode_valid_state(one_for_all, Children, Intensity, Period, Restarts);
decode_state_strategy(rest_for_one, Children, Intensity, Period, Restarts) ->
    decode_valid_state(rest_for_one, Children, Intensity, Period, Restarts);
decode_state_strategy(simple_one_for_one, Children, Intensity, Period, Restarts) ->
    decode_valid_state(simple_one_for_one, Children, Intensity, Period, Restarts);
decode_state_strategy(_, _, _, _, _) ->
    {error, unsupported_supervisor_state}.

decode_valid_state(Strategy, {Ids, Database} = Children, Intensity, Period, Restarts) when
    is_list(Ids),
    is_map(Database),
    is_integer(Intensity),
    Intensity >= 0,
    is_integer(Period),
    Period > 0,
    is_list(Restarts)
->
    case normalize_timestamps(Restarts) of
        {ok, Timestamps} ->
            Base = #{
                strategy => Strategy,
                intensity => Intensity,
                period => Period,
                restarts => Timestamps,
                start_order => start_order(Strategy, Children)
            },
            add_dynamic_spec(Strategy, Children, Base);
        error ->
            {error, unsupported_supervisor_state}
    end;
decode_valid_state(_, _, _, _, _) ->
    {error, unsupported_supervisor_state}.

normalize_timestamps([]) ->
    {ok, []};
normalize_timestamps([Timestamp | Rest]) when is_integer(Timestamp) ->
    case normalize_timestamps(Rest) of
        {ok, Timestamps} -> {ok, [Timestamp | Timestamps]};
        error -> error
    end;
normalize_timestamps(_) ->
    error.

-spec start_order(ides_family:supervisor_strategy(), {list(), map()}) -> [term()].
start_order(simple_one_for_one, _) ->
    [];
start_order(_, {Ids, _Database}) ->
    %% OTP stores ordinary child ids in termination (reverse start) order.
    lists:reverse(Ids).

-spec add_dynamic_spec(ides_family:supervisor_strategy(), {list(), map()}, map()) ->
    {ok, state_info()} | {error, term()}.
add_dynamic_spec(simple_one_for_one, {[Id], Database}, Info) ->
    case maps:find(Id, Database) of
        {ok, Child} ->
            case child_record_to_spec(Child) of
                {ok, Spec} -> {ok, Info#{dynamic_spec => Spec}};
                {error, _} = Error -> Error
            end;
        error ->
            {error, unsupported_supervisor_state}
    end;
add_dynamic_spec(simple_one_for_one, _, _) ->
    {error, unsupported_supervisor_state};
add_dynamic_spec(_, _, Info) ->
    {ok, Info}.

-spec child_record_to_spec(term()) -> {ok, child_spec()} | {error, term()}.
child_record_to_spec(Child) when
    is_tuple(Child), tuple_size(Child) =:= 9, element(1, Child) =:= child
->
    normalize_spec(#{
        id => element(3, Child),
        start => element(4, Child),
        restart => element(5, Child),
        significant => element(6, Child),
        shutdown => element(7, Child),
        type => element(8, Child),
        modules => element(9, Child)
    });
child_record_to_spec(_) ->
    {error, unsupported_supervisor_state}.

-doc "Call supervisor:which_children/1 without calling arbitrary processes or self.".
-spec which_children(SupPid :: pid()) -> {ok, [child_tuple()]} | {error, term()}.
which_children(SupPid) when is_pid(SupPid) ->
    case ensure_supervisor(SupPid) of
        ok when SupPid =:= self() ->
            {error, calling_self};
        ok ->
            try supervisor:which_children(SupPid) of
                Children when is_list(Children) ->
                    case lists:all(fun valid_child_tuple/1, Children) of
                        true -> {ok, Children};
                        false -> {error, {unexpected_children, Children}}
                    end
            catch
                Class:Reason ->
                    {error, call_reason(SupPid, Class, Reason)}
            end;
        {error, _} = Error ->
            Error
    end;
which_children(_) ->
    {error, not_a_pid}.

-spec valid_child_tuple(term()) -> boolean().
valid_child_tuple({_, Child, Type, Modules}) when
    is_pid(Child); Child =:= restarting; Child =:= undefined
->
    valid_type_and_modules(Type, Modules);
valid_child_tuple(_) ->
    false.

-doc "Put which_children output in declared start order, except for dynamic pools.".
-spec ordered_children([child_tuple()], ides_family:supervisor_strategy()) -> [child_tuple()].
ordered_children(Children, simple_one_for_one) ->
    %% Dynamic children have ids of undefined and no declared start ordering.
    Children;
ordered_children(Children, _) ->
    %% OTP 27/28 which_children returns termination order for static children.
    lists:reverse(Children).

-doc "Fetch a child specification by id, or by pid for a simple_one_for_one child.".
-spec child_spec(SupPid :: pid(), IdOrPid :: term()) ->
    {ok, child_spec()} | {error, term()}.
child_spec(SupPid, IdOrPid) ->
    case supervisor_state(SupPid) of
        {ok, #{strategy := Strategy}} -> child_spec(SupPid, IdOrPid, Strategy);
        {error, _} = Error -> Error
    end.

-doc "Fetch and validate a child specification using an already decoded strategy.".
-spec child_spec(
    SupPid :: pid(), IdOrPid :: term(), Strategy :: ides_family:supervisor_strategy()
) -> {ok, child_spec()} | {error, term()}.
child_spec(SupPid, IdOrPid, simple_one_for_one) when
    IdOrPid =:= restarting; IdOrPid =:= undefined
->
    dynamic_child_spec(SupPid, IdOrPid);
child_spec(SupPid, IdOrPid, Strategy) ->
    case get_childspec(SupPid, IdOrPid) of
        {ok, Spec} ->
            normalize_spec(Spec);
        {error, _} when Strategy =:= simple_one_for_one, is_pid(IdOrPid) ->
            %% Prefer the public capability wherever it is implemented
            %% (including current OTP 27 and 28). If an older OTP 27 patch
            %% cannot look up a dynamic pid, validate pool membership and use
            %% its template instead. The fallback rechecks supervisor liveness.
            dynamic_child_spec(SupPid, IdOrPid);
        {error, _} = Error ->
            Error
    end.

-spec get_childspec(pid(), term()) -> {ok, term()} | {error, term()}.
get_childspec(SupPid, IdOrPid) ->
    case erlang:function_exported(supervisor, get_childspec, 2) of
        false ->
            {error, get_childspec_unsupported};
        true ->
            try supervisor:get_childspec(SupPid, IdOrPid) of
                {ok, _} = Ok -> Ok;
                {error, _} = Error -> Error
            catch
                Class:Reason ->
                    {error, call_reason(SupPid, Class, Reason)}
            end
    end.

-spec dynamic_child_spec(pid(), term()) -> {ok, child_spec()} | {error, term()}.
dynamic_child_spec(SupPid, IdOrPid) ->
    case supervisor_state(SupPid) of
        {ok, #{strategy := simple_one_for_one, dynamic_spec := Spec}} ->
            case dynamic_member(SupPid, IdOrPid) of
                true -> {ok, Spec};
                false -> {error, not_found};
                {error, _} = Error -> Error
            end;
        {ok, _} ->
            {error, unsupported_supervisor_state};
        {error, _} = Error ->
            Error
    end.

-spec dynamic_member(pid(), term()) -> boolean() | {error, term()}.
dynamic_member(_SupPid, restarting) ->
    true;
dynamic_member(_SupPid, undefined) ->
    true;
dynamic_member(SupPid, Pid) when is_pid(Pid) ->
    case which_children(SupPid) of
        {ok, Children} ->
            lists:any(fun({_, Child, _, _}) -> Child =:= Pid end, Children);
        {error, _} = Error ->
            Error
    end.

-spec normalize_spec(term()) -> {ok, child_spec()} | {error, term()}.
normalize_spec({Id, Start, Restart, Shutdown, Type, Modules}) ->
    normalize_spec(#{
        id => Id,
        start => Start,
        restart => Restart,
        shutdown => Shutdown,
        type => Type,
        modules => Modules
    });
normalize_spec(Spec0) when is_map(Spec0) ->
    Type = maps:get(type, Spec0, worker),
    DefaultShutdown = default_shutdown(Type),
    Spec = #{
        id => maps:get(id, Spec0, undefined),
        start => maps:get(start, Spec0, undefined),
        restart => maps:get(restart, Spec0, permanent),
        shutdown => maps:get(shutdown, Spec0, DefaultShutdown),
        type => Type,
        modules => maps:get(modules, Spec0, [])
    },
    WithSignificant =
        case maps:find(significant, Spec0) of
            {ok, Significant} -> Spec#{significant => Significant};
            error -> Spec
        end,
    SignificantValue = maps:get(significant, WithSignificant, false),
    validate_normalized_spec(WithSignificant, Spec0, SignificantValue).

-spec default_shutdown(term()) -> brutal_kill | timeout().
default_shutdown(supervisor) -> infinity;
default_shutdown(_) -> 5000.

validate_normalized_spec(#{restart := permanent} = Spec, Original, Significant) ->
    validate_normalized_shutdown(Spec, Original, Significant);
validate_normalized_spec(#{restart := transient} = Spec, Original, Significant) ->
    validate_normalized_shutdown(Spec, Original, Significant);
validate_normalized_spec(#{restart := temporary} = Spec, Original, Significant) ->
    validate_normalized_shutdown(Spec, Original, Significant);
validate_normalized_spec(_Spec, Original, _Significant) ->
    {error, {invalid_child_spec, Original}}.

validate_normalized_shutdown(#{shutdown := brutal_kill} = Spec, Original, Significant) ->
    validate_normalized_fields(Spec, Original, Significant);
validate_normalized_shutdown(#{shutdown := infinity} = Spec, Original, Significant) ->
    validate_normalized_fields(Spec, Original, Significant);
validate_normalized_shutdown(#{shutdown := Shutdown} = Spec, Original, Significant) when
    is_integer(Shutdown), Shutdown >= 0
->
    validate_normalized_fields(Spec, Original, Significant);
validate_normalized_shutdown(_Spec, Original, _Significant) ->
    {error, {invalid_child_spec, Original}}.

validate_normalized_fields(#{type := worker} = Spec, Original, Significant) ->
    validate_normalized_modules(Spec, Original, Significant);
validate_normalized_fields(#{type := supervisor} = Spec, Original, Significant) ->
    validate_normalized_modules(Spec, Original, Significant);
validate_normalized_fields(_Spec, Original, _Significant) ->
    {error, {invalid_child_spec, Original}}.

validate_normalized_modules(#{modules := dynamic} = Spec, Original, Significant) ->
    validate_normalized_significant(Spec, Original, Significant);
validate_normalized_modules(#{modules := Modules} = Spec, Original, Significant) when
    is_list(Modules)
->
    validate_normalized_significant(Spec, Original, Significant);
validate_normalized_modules(_Spec, Original, _Significant) ->
    {error, {invalid_child_spec, Original}}.

validate_normalized_significant(Spec, _Original, Significant) when is_boolean(Significant) ->
    {ok, Spec};
validate_normalized_significant(_Spec, Original, _Significant) ->
    {error, {invalid_child_spec, Original}}.

-spec valid_type_and_modules(term(), term()) -> boolean().
valid_type_and_modules(Type, Modules) ->
    (Type =:= worker orelse Type =:= supervisor) andalso
        (Modules =:= dynamic orelse is_list(Modules)).

-doc "Keep exactly the restart timestamps that OTP considers inside the period.".
-spec active_restarts([integer()], pos_integer(), integer()) -> [integer()].
active_restarts(Restarts, Period, Now) when
    is_list(Restarts), is_integer(Period), is_integer(Now)
->
    Threshold = Now - Period,
    [Restart || Restart <- Restarts, Restart >= Threshold].

-spec ensure_supervisor(pid()) -> ok | {error, term()}.
ensure_supervisor(Pid) ->
    case erlang:process_info(Pid) of
        undefined ->
            {error, process_not_alive};
        _ ->
            case is_supervisor(Pid) of
                true -> ok;
                false -> {error, not_a_supervisor}
            end
    end.

-spec call_reason(pid(), error | exit | throw, term()) -> term().
call_reason(Pid, _Class, Reason) ->
    case erlang:process_info(Pid) of
        undefined -> process_not_alive;
        _ -> {supervisor_call_failed, Reason}
    end.
