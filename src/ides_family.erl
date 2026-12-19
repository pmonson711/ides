-module(ides_family).

-moduledoc "Type definitions and tree-walking primitives for ides.".
-export([ancestors/1, get_ancestors/1, parent_info/1]).
-export_type([
    process/0,
    supervisor_process/0,
    child_process/0,
    supervisor_strategy/0,
    child_restart_type/0,
    parent_info/0,
    link_info/0,
    monitor_info/0,
    kill_source/0,
    intensity_info/0,
    init_analysis_result/0,
    child_init_info/0
]).

-doc "Restart strategy of a supervisor.".
-type supervisor_strategy() ::
    one_for_one
    | one_for_all
    | rest_for_one
    | simple_one_for_one.

-doc "Restart type of a child process.".
-type child_restart_type() ::
    permanent
    | transient
    | temporary.

-doc """
A worker (leaf) process. Includes its `restart_type` as defined
in the parent supervisor's child spec.
""".
-type child_process() :: #{
    name := string(),
    pid := pid(),
    type := worker,
    restart_type := child_restart_type()
}.

-doc """
A supervisor process. Contains its `strategy` and ordered list
of `children`. When this supervisor is also a child of another
supervisor, `restart_type` is present.
""".
-type supervisor_process() :: #{
    name := string(),
    pid := pid(),
    type := supervisor,
    strategy := supervisor_strategy(),
    restart_type => child_restart_type(),
    children := [process()]
}.

-doc "A process in the supervision tree: a supervisor or a worker.".
-type process() :: supervisor_process() | child_process().

-type child_runtime_info() :: #{
    id := term(),
    pid := pid() | undefined,
    phase := running | restarting | undefined,
    type := worker | supervisor,
    modules := [module()] | dynamic,
    restart_type => child_restart_type(),
    shutdown => brutal_kill | timeout()
}.

-type parent_info() :: #{
    sup_pid := pid(),
    sup_strategy := supervisor_strategy(),
    target_pid := pid(),
    target_restart_type := child_restart_type(),
    target_position := pos_integer(),
    children := [child_runtime_info()],
    child_pids := [{term(), pid()}]
}.

-doc "Link relationship info for a process.".
-type link_info() :: #{
    links := [pid() | port()],
    traps_exits := boolean()
}.

-doc "Monitor relationship info for a process.".
-type monitor_info() :: #{
    monitors := [pid() | port() | {atom(), atom()}],
    monitored_by := [pid() | port() | erlang:nif_resource()]
}.

-doc "Tagged source of a kill: which process and by what mechanism.".
-type kill_source() ::
    {ancestor, pid()}
    | {sibling, pid()}
    | {link, pid() | port()}
    | {monitor, pid() | port() | {atom(), atom()}}.

-doc "Restart intensity information for a supervisor.".
-type intensity_info() :: #{
    max_restarts := non_neg_integer(),
    max_period := non_neg_integer(),
    current_count => non_neg_integer(),
    remaining => non_neg_integer()
}.

-doc """
Result of `init_analysis/1`: current child phases and a worst-case count of
children whose restart types can consume restart intensity. This is a runtime
snapshot, not a measurement of elapsed initialization time.
""".
-type init_analysis_result() :: #{
    supervisor := pid(),
    sup_strategy := supervisor_strategy(),
    sup_intensity := intensity_info(),
    target_pid := pid(),
    total_children := non_neg_integer(),
    children := [child_init_info()],
    worst_case_restarts := non_neg_integer(),
    remaining_budget := integer()
}.

-doc "Per-child init analysis info.".
-type child_init_info() :: #{
    id := term(),
    pid := pid() | undefined,
    restart_type := child_restart_type(),
    shutdown := brutal_kill | timeout(),
    phase := running | restarting | undefined,
    counts_against_intensity := boolean()
}.

%% Internal helpers exported for sibling modules.
-export([
    get_restart_type/2,
    resolve_pid/1,
    supervisor_ancestors/1
]).

%% --- Tree walking ---

-doc """
Walk the supervision tree from the topmost verified supervisor ancestor down
to `TargetPid`. A supervisor with no supervising parent is itself a valid root.
Only links in the `$ancestors` chain that still name actual supervisors and
still contain the child are followed; stale proc_lib ancestors are ignored.
""".
-spec ancestors(TargetPid :: pid()) -> {ok, process()} | {error, term()}.
ancestors(TargetPid) when is_pid(TargetPid) ->
    case ides_otp:is_supervisor(TargetPid) of
        true ->
            case supervisor_ancestors(TargetPid) of
                {ok, [_ | _] = Ancestors} ->
                    walk_down(lists:last(Ancestors), TargetPid);
                {error, process_not_alive} ->
                    {error, process_not_alive};
                {error, _} ->
                    %% A root supervisor commonly has an application master or
                    %% an ordinary proc_lib parent, not another supervisor.
                    walk_down(TargetPid, TargetPid)
            end;
        false ->
            case supervisor_ancestors(TargetPid) of
                {ok, [_ | _] = Ancestors} ->
                    walk_down(lists:last(Ancestors), TargetPid);
                {error, _} = Error ->
                    Error
            end
    end;
ancestors(_) ->
    {error, not_a_pid}.

-doc """
Return verified supervisor ancestors, nearest first. Each supervisor must be
alive and its current child list must still contain the preceding process.
""".
-spec supervisor_ancestors(Pid :: pid()) -> {ok, [pid()]} | {error, term()}.
supervisor_ancestors(Pid) when is_pid(Pid) ->
    case direct_supervisor_parent(Pid) of
        {ok, ParentPid, _Children} ->
            {ok, [ParentPid | verified_ancestor_prefix(ParentPid)]};
        {error, _} = Error ->
            Error
    end;
supervisor_ancestors(_) ->
    {error, not_a_pid}.

-spec verified_ancestor_prefix(Pid :: pid()) -> [pid()].
verified_ancestor_prefix(Pid) ->
    case direct_supervisor_parent(Pid) of
        {ok, ParentPid, _Children} -> [ParentPid | verified_ancestor_prefix(ParentPid)];
        {error, _} -> []
    end.

-spec direct_supervisor_parent(Pid :: pid()) ->
    {ok, pid(), [ides_otp:child_tuple()]} | {error, term()}.
direct_supervisor_parent(Pid) ->
    case get_ancestors(Pid) of
        {ok, [Parent | _]} -> resolve_supervisor_parent(Parent, Pid);
        {ok, []} -> {error, no_supervisor_parent};
        {error, no_ancestors} -> {error, no_supervisor_parent};
        {error, no_dictionary} -> {error, no_supervisor_parent};
        {error, _} = Error -> Error
    end.

resolve_supervisor_parent(Parent, Pid) ->
    case safe_resolve(Parent) of
        {ok, ParentPid} when ParentPid =:= Pid ->
            {error, {invalid_supervisor_parent, ParentPid}};
        {ok, ParentPid} when ParentPid =:= self() ->
            case ides_otp:is_supervisor(ParentPid) of
                true -> {error, calling_self};
                false -> {error, no_supervisor_parent}
            end;
        {ok, ParentPid} ->
            supervisor_children(ParentPid, Pid);
        {error, _} ->
            {error, no_supervisor_parent}
    end.

supervisor_children(ParentPid, Pid) ->
    case ides_otp:which_children(ParentPid) of
        {ok, Children} -> supervisor_children_result(ParentPid, Pid, Children);
        {error, not_a_supervisor} -> {error, no_supervisor_parent};
        {error, _} = Error -> Error
    end.

supervisor_children_result(ParentPid, Pid, Children) ->
    case child_member(Pid, Children) of
        true -> {ok, ParentPid, Children};
        false -> {error, {target_not_found, Pid}}
    end.

-spec child_member(pid(), [ides_otp:child_tuple()]) -> boolean().
child_member(Pid, Children) ->
    lists:any(fun({_, Child, _, _}) -> Child =:= Pid end, Children).

-spec safe_resolve(term()) -> {ok, pid()} | {error, term()}.
safe_resolve(Term) ->
    try resolve_pid(Term) of
        Pid -> {ok, Pid}
    catch
        error:Reason -> {error, Reason}
    end.

-spec resolve_pid(Pid :: term()) -> pid().
resolve_pid(Pid) when is_pid(Pid) ->
    Pid;
resolve_pid(Pid) when is_atom(Pid) ->
    case whereis(Pid) of
        undefined ->
            error({unresolved_registered_name, Pid});
        Pid2 when is_pid(Pid2) ->
            Pid2
    end;
resolve_pid(Pid) ->
    error({not_a_pid, Pid}).

-spec get_ancestors(Pid :: pid()) -> {ok, [term()]} | {error, term()}.
get_ancestors(Pid) when is_pid(Pid) ->
    case erlang:process_info(Pid, dictionary) of
        {dictionary, Dict} ->
            case proplists:get_value('$ancestors', Dict) of
                undefined ->
                    {error, no_ancestors};
                Ancestors when is_list(Ancestors) ->
                    {ok, Ancestors};
                _ ->
                    {error, invalid_ancestors}
            end;
        undefined ->
            {error, process_not_alive};
        _ ->
            {error, no_dictionary}
    end;
get_ancestors(_) ->
    {error, not_a_pid}.

-spec walk_down(RootPid :: pid(), TargetPid :: pid()) -> {ok, process()} | {error, term()}.
walk_down(RootPid, TargetPid) when is_pid(RootPid) ->
    case erlang:process_info(RootPid, status) of
        undefined ->
            {error, {process_not_alive, RootPid}};
        _ ->
            try walk_supervisor(RootPid, TargetPid) of
                Tree -> {ok, Tree}
            catch
                error:Reason -> {error, Reason};
                exit:Reason -> {error, {exit, Reason}}
            end
    end.

-spec walk_supervisor(SupPid :: pid(), TargetPid :: pid()) -> process().
walk_supervisor(SupPid, TargetPid) ->
    Name = get_name(SupPid),
    Strategy = get_strategy(SupPid),
    ChildList =
        case ides_otp:which_children(SupPid) of
            {ok, RawChildren} -> ides_otp:ordered_children(RawChildren, Strategy);
            {error, Reason} -> error({supervisor_unavailable, SupPid, Reason})
        end,
    Children = lists:filtermap(
        fun(Child) -> walk_child_maybe(SupPid, Strategy, Child, TargetPid) end, ChildList
    ),
    #{
        name => Name,
        pid => SupPid,
        type => supervisor,
        strategy => Strategy,
        children => Children
    }.

-spec walk_child_maybe(
    pid(), supervisor_strategy(), ides_otp:child_tuple(), pid()
) -> {true, process()} | false.
walk_child_maybe(SupPid, Strategy, {Id, ChildPid, Type, Modules}, TargetPid) when
    is_pid(ChildPid)
->
    {true, walk_child(SupPid, Strategy, {Id, ChildPid, Type, Modules}, TargetPid)};
walk_child_maybe(_SupPid, _Strategy, {_Id, _ChildPid, _Type, _Modules}, _TargetPid) ->
    false.

-spec walk_child(pid(), supervisor_strategy(), ides_otp:live_child_tuple(), pid()) -> process().
walk_child(SupPid, Strategy, {Id, ChildPid, worker, _Modules}, _TargetPid) ->
    Name = get_name(ChildPid),
    RestartType = child_restart_type(SupPid, Strategy, Id, ChildPid),
    #{name => Name, pid => ChildPid, type => worker, restart_type => RestartType};
walk_child(SupPid, Strategy, {Id, ChildPid, supervisor, _Modules}, TargetPid) ->
    RestartType = child_restart_type(SupPid, Strategy, Id, ChildPid),
    ChildTree = walk_supervisor(ChildPid, TargetPid),
    ChildTree#{restart_type => RestartType}.

-spec child_restart_type(pid(), supervisor_strategy(), term(), pid()) -> child_restart_type().
child_restart_type(SupPid, Strategy, Id, ChildPid) ->
    Key = child_spec_key(Strategy, Id, ChildPid),
    restart_type_from_spec(ides_otp:child_spec(SupPid, Key, Strategy), SupPid, Key).

-spec child_spec_key(supervisor_strategy(), term(), pid() | restarting | undefined) -> term().
child_spec_key(simple_one_for_one, _Id, ChildPid) -> ChildPid;
child_spec_key(_, Id, _ChildPid) -> Id.

-spec get_name(Pid :: pid()) -> string().
get_name(Pid) ->
    case erlang:process_info(Pid, registered_name) of
        {registered_name, Name} when is_atom(Name) ->
            atom_to_list(Name);
        _ ->
            case proc_lib:translate_initial_call(Pid) of
                {proc_lib, init_p, 5} ->
                    case erlang:process_info(Pid, initial_call) of
                        {initial_call, {M, F, A}} ->
                            format_mfa(M, F, A);
                        _ ->
                            pid_to_list(Pid)
                    end;
                {M, F, A} ->
                    format_mfa(M, F, A)
            end
    end.

-spec format_mfa(M :: atom(), F :: atom(), A :: non_neg_integer()) -> string().
format_mfa(M, F, A) ->
    lists:flatten(io_lib:format("~s:~s/~B", [M, F, A])).

-spec get_strategy(SupPid :: pid()) -> supervisor_strategy().
get_strategy(SupPid) ->
    case ides_otp:supervisor_state(SupPid) of
        {ok, #{strategy := Strategy}} -> Strategy;
        {error, Reason} -> error({supervisor_unavailable, SupPid, Reason})
    end.

-doc "Internal restart-type lookup; lookup failures raise instead of inventing permanent.".
-spec get_restart_type(SupPid :: pid(), Id :: term()) -> child_restart_type().
get_restart_type(SupPid, Id) ->
    restart_type_from_spec(ides_otp:child_spec(SupPid, Id), SupPid, Id).

restart_type_from_spec({ok, #{restart := RestartType}}, _SupPid, _Key) ->
    RestartType;
restart_type_from_spec({error, Reason}, SupPid, Key) ->
    error({child_spec_unavailable, SupPid, Key, Reason}).

%% --- Parent info ---

-spec parent_info(Pid :: pid()) -> {ok, parent_info()} | {error, term()}.
parent_info(Pid) when is_pid(Pid) ->
    case direct_supervisor_parent(Pid) of
        {ok, ParentPid, RawChildren} ->
            case ides_otp:supervisor_state(ParentPid) of
                {ok, #{strategy := Strategy}} ->
                    Ordered = ides_otp:ordered_children(RawChildren, Strategy),
                    Children = [runtime_child_info(ParentPid, Strategy, Child) || Child <- Ordered],
                    case target_details(Pid, Children) of
                        {ok, Position, #{restart_type := RestartType}} ->
                            {ok, #{
                                sup_pid => ParentPid,
                                sup_strategy => Strategy,
                                target_pid => Pid,
                                target_restart_type => RestartType,
                                target_position => Position,
                                children => Children,
                                child_pids => child_pids(Children)
                            }};
                        {ok, _Position, _MissingMetadata} ->
                            {error, {target_child_spec_unavailable, Pid}};
                        {error, _} = Error ->
                            Error
                    end;
                {error, _} = Error ->
                    Error
            end;
        {error, no_supervisor_parent} ->
            {error, no_supervisor_parent};
        {error, _} = Error ->
            Error
    end;
parent_info(_) ->
    {error, not_a_pid}.

-spec runtime_child_info(pid(), supervisor_strategy(), ides_otp:child_tuple()) ->
    child_runtime_info().
runtime_child_info(SupPid, Strategy, {Id, Child, Type, Modules}) ->
    {Pid, Phase} = child_phase(Child),
    Key = child_spec_key(Strategy, Id, Child),
    Base = #{id => Id, pid => Pid, phase => Phase, type => Type, modules => Modules},
    case ides_otp:child_spec(SupPid, Key, Strategy) of
        {ok, #{restart := RestartType, shutdown := Shutdown}} ->
            Base#{restart_type => RestartType, shutdown => Shutdown};
        {error, _} ->
            %% A concurrently deleted sibling must not invent metadata. The
            %% target is checked by parent_info/1 and init_analysis retries
            %% missing sibling metadata before using it.
            Base
    end.

-spec child_phase(pid() | restarting | undefined) ->
    {pid() | undefined, running | restarting | undefined}.
child_phase(Child) when is_pid(Child) -> {Child, running};
child_phase(restarting) -> {undefined, restarting};
child_phase(undefined) -> {undefined, undefined}.

-spec target_details(pid(), [child_runtime_info()]) ->
    {ok, pos_integer(), child_runtime_info()} | {error, term()}.
target_details(Pid, Children) ->
    target_details(Pid, Children, 1).

-spec target_details(pid(), [child_runtime_info()], pos_integer()) ->
    {ok, pos_integer(), child_runtime_info()} | {error, term()}.
target_details(Pid, [#{pid := Pid} = Child | _], Position) ->
    {ok, Position, Child};
target_details(Pid, [_ | Rest], Position) ->
    target_details(Pid, Rest, Position + 1);
target_details(Pid, [], _Position) ->
    {error, {target_not_found, Pid}}.

-spec child_pids([child_runtime_info()]) -> [{term(), pid()}].
child_pids(Children) ->
    [{Id, Pid} || #{id := Id, pid := Pid} <- Children, is_pid(Pid)].
