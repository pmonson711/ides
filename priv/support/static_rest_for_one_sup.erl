-module(static_rest_for_one_sup).
-behaviour(supervisor).

-export([start_link/0, init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    SupFlags = #{strategy => rest_for_one, intensity => 2, period => 9},
    Children = [
        #{
            id => rest_worker_a,
            start => {static_worker, start_link, []},
            restart => permanent,
            type => worker
        },
        #{
            id => rest_temporary,
            start => {static_other_worker, start_link, []},
            restart => temporary,
            type => worker
        },
        #{
            id => rest_worker_b,
            start => {static_worker, start_link, []},
            restart => transient,
            type => worker
        },
        #{
            id => rest_other,
            start => {static_other_worker, start_link, []},
            restart => transient,
            type => worker
        }
    ],
    {ok, {SupFlags, Children}}.
