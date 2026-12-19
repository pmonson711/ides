-module(static_nested_child_sup).
-behaviour(supervisor).

-export([start_link/0, init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    SupFlags = #{strategy => rest_for_one},
    Children = [
        #{
            id => nested_worker,
            start => {static_worker, start_link, []},
            type => worker
        }
    ],
    {ok, {SupFlags, Children}}.
