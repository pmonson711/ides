-module(static_nested_root_sup).
-behaviour(supervisor).

-export([start_link/0, init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    SupFlags = #{},
    Children = [
        #{
            id => nested_sup,
            start => {static_nested_child_sup, start_link, []},
            restart => permanent,
            type => supervisor
        }
    ],
    {ok, {SupFlags, Children}}.
