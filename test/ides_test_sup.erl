-module(ides_test_sup).

-behaviour(supervisor).

-export([
    start_link/3,
    start_link/5,
    init/1,
    start_child/0,
    start_named_child/1,
    start_flaky_child/1,
    ignore_child/0,
    child_init/1,
    command/2
]).

start_link(Name, Strategy, Children) ->
    start_link(Name, Strategy, 1, 5, Children).

start_link(Name, Strategy, Intensity, Period, Children) ->
    supervisor:start_link({local, Name}, ?MODULE, {Strategy, Intensity, Period, Children}).

init({Strategy, Intensity, Period, Children}) ->
    SupFlags = #{strategy => Strategy, intensity => Intensity, period => Period},
    {ok, {SupFlags, Children}}.

start_child() ->
    proc_lib:start_link(?MODULE, child_init, [self()], infinity, []).

start_named_child(Name) ->
    proc_lib:start_link(?MODULE, child_init, [{register, Name}], infinity, []).

%% Succeed at initial startup and fail every automatic restart. This leaves a
%% real OTP child in the restarting state while the supervisor remains able to
%% answer calls between retry casts.
start_flaky_child(Attempts) ->
    case atomics:add_get(Attempts, 1, 1) of
        1 -> start_child();
        _ -> {error, intentional_restart_failure}
    end.

ignore_child() ->
    ignore.

child_init({register, Name}) ->
    register(Name, self()),
    proc_lib:init_ack({ok, self()}),
    child_loop();
child_init(_Parent) ->
    proc_lib:init_ack({ok, self()}),
    child_loop().

command(Pid, Request) ->
    Ref = make_ref(),
    Pid ! {command, self(), Ref, Request},
    receive
        {Ref, Reply} -> Reply
    after 5000 -> error({child_command_timeout, Pid, Request})
    end.

child_loop() ->
    receive
        stop ->
            ok;
        {exit, Reason} ->
            exit(Reason);
        {command, From, Ref, Request} ->
            {Reply, Continue} = command_reply(Request),
            From ! {Ref, Reply},
            case Continue of
                true -> child_loop();
                false -> ok
            end
    after 30000 -> ok
    end.

command_reply({set_ancestors, Ancestors}) ->
    put('$ancestors', Ancestors),
    {ok, true};
command_reply({link, Pid}) ->
    link(Pid),
    {ok, true};
command_reply({unlink, Pid}) ->
    unlink(Pid),
    {ok, true};
command_reply({trap_exit, Boolean}) ->
    process_flag(trap_exit, Boolean),
    {ok, true};
command_reply({monitor, Type, Entity}) ->
    {erlang:monitor(Type, Entity), true};
command_reply(stop) ->
    {ok, false};
command_reply(Request) ->
    {{unknown_command, Request}, true}.
