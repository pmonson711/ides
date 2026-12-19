-module(ides_static).

-export([
    supervisor_tree/1,
    kill_graph/2,
    ancestors/2,
    siblings/2,
    intensity_info/2,
    format/2,
    format_tree/1,
    print/2,
    find_process_by_name/2,
    find_by_target/2
]).

-export_type([
    t/0,
    worker_process/0,
    supervisor_process/0,
    static_process/0,
    intensity_info/0,
    kill_source/0,
    static_error/0,
    static_warning/0,
    static_failure/0,
    static_target/0
]).

-type node_path() :: [term()].
-type static_target() :: module() | {path, node_path()}.

-type worker_process() :: #{
    id := term(),
    path := node_path(),
    name := string(),
    module := module(),
    parent := module() | undefined,
    parent_path := node_path() | undefined,
    type := worker,
    restart_type := ides:child_restart_type()
}.

-type supervisor_process() :: #{
    id := term(),
    path := node_path(),
    name := string(),
    module := module(),
    parent := module() | undefined,
    parent_path := node_path() | undefined,
    type := supervisor,
    strategy := ides:supervisor_strategy() | unknown,
    restart_type => ides:child_restart_type(),
    children := [static_process()],
    children_status => unknown,
    intensity := intensity_info() | unknown
}.

-type static_process() :: supervisor_process() | worker_process().

-type diagnostic() :: #{
    severity := error | warning,
    stage := load | parse | graph,
    source => term(),
    module => module(),
    path => node_path(),
    reason := term()
}.

-type t() :: #{
    tree := [static_process()],
    warnings := [static_warning()],
    errors => [static_error()]
}.

-type intensity_info() :: #{
    max_restarts := non_neg_integer(),
    max_period := non_neg_integer()
}.

-type kill_source() :: {ancestor, module()} | {sibling, module()}.

-type static_error() ::
    {missing_beam, module()}
    | {no_debug_info, module()}
    | {not_a_supervisor, module()}
    | {dynamic_child_spec, module()}
    | {unresolvable_module, module()}
    | diagnostic().

-type static_warning() ::
    {unresolvable_module, module()}
    | {dynamic_child_spec, module()}
    | {missing_behaviour, module()}
    | {unknown_children, module()}
    | {unparseable_supervisor, module(), term()}
    | {cyclic_supervisor, [module()]}
    | diagnostic().

-type static_failure() :: #{
    reason := beam_loading_failed | no_supervision_tree,
    errors := [static_error()],
    warnings := [static_warning()]
}.

-doc """
Build the static supervision tree from BEAM files or in-memory BEAM binaries.

Loader and parser diagnostics are retained. A partial result is returned when
at least one usable root remains. If loading fails for every input, or errors
leave no usable tree, `{error, Failure}` is returned instead of an empty
successful tree. Every generated node has a unique `path`; the root element is
its module and subsequent elements are child-spec IDs.
""".
-spec supervisor_tree([ides_static_beam:beam_input()]) ->
    {ok, t()} | {error, static_failure()}.
supervisor_tree(BeamPaths) ->
    case ides_static_beam:load_beams(BeamPaths) of
        {error, Diagnostics} ->
            {error, Diagnostics#{reason => beam_loading_failed}};
        {ok, BeamMap, LoadDiagnostics} ->
            Supervisors = maps:filter(
                fun(_M, Info) -> ides_static_beam:is_supervisor(Info) end,
                BeamMap
            ),
            {AllTrees, ParseErrors, BuildWarnings} = build_trees(Supervisors, BeamMap),
            RootTrees = root_trees(AllTrees),
            Errors = maps:get(errors, LoadDiagnostics) ++ ParseErrors,
            Warnings = ordered_unique(maps:get(warnings, LoadDiagnostics) ++ BuildWarnings),
            case {RootTrees, Errors} of
                {[], [_ | _]} ->
                    {error, #{
                        reason => no_supervision_tree,
                        errors => Errors,
                        warnings => Warnings
                    }};
                _ ->
                    {ok, #{tree => RootTrees, warnings => Warnings, errors => Errors}}
            end
    end.

build_trees(Supervisors, BeamMap) ->
    lists:foldl(
        fun({Module, Info}, {TreesAcc, ErrorAcc, WarnAcc}) ->
            case ides_static_parse:parse_init(Info) of
                {ok, SupFlags, ChildSpecs} ->
                    Path = [Module],
                    {Children, ChildWarnings} = build_children(
                        ChildSpecs,
                        BeamMap,
                        Module,
                        Path,
                        [Module]
                    ),
                    Warnings = child_warnings(SupFlags, Module, ChildWarnings),
                    Tree = supervisor_node(
                        Module,
                        Module,
                        undefined,
                        undefined,
                        Path,
                        SupFlags,
                        Children
                    ),
                    {[Tree | TreesAcc], ErrorAcc, WarnAcc ++ Warnings};
                {error, Reason} ->
                    Diagnostic = #{
                        severity => error,
                        stage => parse,
                        module => Module,
                        source => maps:get(source, Info, Module),
                        path => [Module],
                        reason => Reason
                    },
                    {TreesAcc, ErrorAcc ++ [Diagnostic], WarnAcc}
            end
        end,
        {[], [], []},
        lists:sort(maps:to_list(Supervisors))
    ).

root_trees([]) ->
    [];
root_trees(AllTrees) ->
    AllChildModules = collect_child_modules(AllTrees),
    Roots = trees_without_modules(AllTrees, AllChildModules),
    Reachable = lists:usort(
        lists:flatmap(
            fun(Tree) -> [maps:get(module, N) || N <- collect_nodes([Tree])] end,
            Roots
        )
    ),
    %% Cyclic components have no natural root. Keep any components not already
    %% reachable from a real root instead of silently discarding them.
    Roots ++ trees_without_modules(AllTrees, Reachable).

trees_without_modules(Trees, Modules) ->
    [T || T <- Trees, not lists:member(maps:get(module, T), Modules)].

collect_child_modules(Trees) ->
    lists:flatmap(fun collect_modules/1, Trees).

collect_modules(#{children := Children}) ->
    [maps:get(module, C) || C <- Children] ++ lists:flatmap(fun collect_modules/1, Children);
collect_modules(_) ->
    [].

build_children(ChildSpecs, BeamMap, ParentModule, ParentPath, Visited) ->
    {Children, Warnings} = lists:foldl(
        fun(Child, {KidsAcc, WarnAcc}) ->
            {Kid, Warns} = build_child(Child, BeamMap, ParentModule, ParentPath, Visited),
            {[Kid | KidsAcc], WarnAcc ++ Warns}
        end,
        {[], []},
        ChildSpecs
    ),
    {lists:reverse(Children), Warnings}.

build_child(Child, BeamMap, ParentModule, ParentPath, Visited) ->
    {M, _F, _A} = maps:get(start, Child),
    Id = maps:get(id, Child),
    Path = ParentPath ++ [Id],
    case maps:get(type, Child) of
        supervisor ->
            build_supervisor_child(Child, M, Id, Path, BeamMap, ParentModule, Visited);
        worker ->
            Warns =
                case maps:is_key(M, BeamMap) of
                    true -> [];
                    false -> [{unresolvable_module, M}]
                end,
            {
                #{
                    id => Id,
                    path => Path,
                    name => display_name(Id),
                    module => M,
                    parent => ParentModule,
                    parent_path => ParentPath,
                    type => worker,
                    restart_type => maps:get(restart, Child)
                },
                Warns
            }
    end.

build_supervisor_child(Child, M, Id, Path, BeamMap, ParentModule, Visited) ->
    Base = #{
        id => Id,
        path => Path,
        name => display_name(Id),
        module => M,
        parent => ParentModule,
        parent_path => lists:droplast(Path),
        type => supervisor,
        restart_type => maps:get(restart, Child)
    },
    case lists:member(M, Visited) of
        true ->
            Cycle = lists:reverse([M | Visited]),
            {
                unknown_supervisor(Base),
                [{cyclic_supervisor, Cycle}, {unknown_children, M}]
            };
        false ->
            build_supervisor_from_beam(M, Base, Path, BeamMap, Visited)
    end.

build_supervisor_from_beam(M, Base, Path, BeamMap, Visited) ->
    case maps:find(M, BeamMap) of
        error ->
            {unknown_supervisor(Base), [{unresolvable_module, M}, {unknown_children, M}]};
        {ok, Info} ->
            build_supervisor_from_info(M, Info, Base, Path, BeamMap, Visited)
    end.

build_supervisor_from_info(M, Info, Base, Path, BeamMap, Visited) ->
    case ides_static_beam:is_supervisor(Info) of
        false ->
            {unknown_supervisor(Base), [{missing_behaviour, M}, {unknown_children, M}]};
        true ->
            build_supervisor_from_init(M, Info, Base, Path, BeamMap, Visited)
    end.

build_supervisor_from_init(M, Info, Base, Path, BeamMap, Visited) ->
    case ides_static_parse:parse_init(Info) of
        {ok, SupFlags, ChildSpecs} ->
            {Children, ChildWarnings} = build_children(
                ChildSpecs,
                BeamMap,
                M,
                Path,
                [M | Visited]
            ),
            Warnings = child_warnings(SupFlags, M, ChildWarnings),
            Node = supervisor_node_from_base(Base, SupFlags, Children),
            {Node, Warnings};
        {error, Reason} ->
            {
                unknown_supervisor(Base),
                [{unparseable_supervisor, M, Reason}, {unknown_children, M}]
            }
    end.

unknown_supervisor(Base) ->
    Base#{strategy => unknown, intensity => unknown, children => [], children_status => unknown}.

supervisor_node(Module, Id, Parent, ParentPath, Path, SupFlags, Children) ->
    Base = #{
        id => Id,
        path => Path,
        name => display_name(Id),
        module => Module,
        parent => Parent,
        parent_path => ParentPath,
        type => supervisor
    },
    supervisor_node_from_base(Base, SupFlags, Children).

supervisor_node_from_base(Base, SupFlags, Children) ->
    Base#{
        strategy => maps:get(strategy, SupFlags),
        children => Children,
        intensity => #{
            max_restarts => maps:get(intensity, SupFlags),
            max_period => maps:get(period, SupFlags)
        }
    }.

display_name(Name) when is_atom(Name) -> atom_to_list(Name);
display_name(Name) when is_list(Name) ->
    case io_lib:printable_unicode_list(Name) of
        true -> Name;
        false -> lists:flatten(io_lib:format("~p", [Name]))
    end;
display_name(Name) ->
    lists:flatten(io_lib:format("~p", [Name])).

child_warnings(SupFlags, M, ChildWarnings) ->
    case maps:get(strategy, SupFlags) of
        simple_one_for_one -> [{dynamic_child_spec, M} | ChildWarnings];
        _ -> ChildWarnings
    end.

-doc "Return restart intensity policy for a supervisor module or exact node path.".
-spec intensity_info(static_target(), t()) ->
    {ok, intensity_info()} | {error, not_found}.
intensity_info(Target, #{tree := Trees}) ->
    case select_nodes(Target, Trees) of
        [#{type := supervisor, intensity := Intensity} | _] when is_map(Intensity) ->
            {ok, Intensity};
        [_ | _] ->
            {error, not_found};
        [] ->
            {error, not_found}
    end.

-doc """
Return modules that could cause the target process to be killed.

An exact `{path, Path}` selector describes one node. A module selector is an
intentional aggregate over every instance of that module; this matters when a
module has several child IDs. Temporary children are never treated as cascade
triggers for `one_for_all` or `rest_for_one`.
""".
-spec kill_graph(static_target(), t()) -> {ok, [module()]} | {error, not_found}.
kill_graph(Target, #{tree := Trees}) ->
    case select_nodes(Target, Trees) of
        [] ->
            {error, not_found};
        _ ->
            Killers = lists:flatmap(
                fun(Tree) -> killers_in_node(Target, Tree, [], undefined) end,
                Trees
            ),
            {ok, ordered_unique(Killers)}
    end.

killers_in_node(Target, #{type := supervisor, children := Children} = Node, Ancestors, Parent) ->
    Own = killers_for_target(Target, Node, Ancestors, Parent),
    NextAncestors = Ancestors ++ [Node],
    CurrentParent = {maps:get(strategy, Node), Children},
    Own ++
        lists:flatmap(
            fun(Child) ->
                %% A cascade that kills an ancestor also kills everything below it.
                %% Include triggering siblings at every level on a matching path.
                Inherited =
                    case subtree_matches(Target, Child) of
                        true -> killer_siblings(CurrentParent, Child);
                        false -> []
                    end,
                killers_in_node(Target, Child, NextAncestors, CurrentParent) ++ Inherited
            end,
            Children
        );
killers_in_node(Target, Node, Ancestors, Parent) ->
    killers_for_target(Target, Node, Ancestors, Parent).

killers_for_target(Target, Node, Ancestors, Parent) ->
    case matches_target(Target, Node) of
        true -> [maps:get(module, A) || A <- Ancestors] ++ killer_siblings(Parent, Node);
        false -> []
    end.

subtree_matches(Target, Node) ->
    matches_target(Target, Node) orelse
        case Node of
            #{type := supervisor, children := Children} ->
                lists:any(fun(Child) -> subtree_matches(Target, Child) end, Children);
            _ ->
                false
        end.

killer_siblings(undefined, _Target) ->
    [];
killer_siblings({Strategy, Children}, Target) ->
    Candidates =
        case Strategy of
            one_for_all ->
                [C || C <- Children, not same_node(C, Target)];
            rest_for_one ->
                lists:takewhile(fun(C) -> not same_node(C, Target) end, Children);
            _ ->
                []
        end,
    [
        maps:get(module, C)
     || C <- Candidates,
        maps:get(restart_type, C, permanent) =/= temporary
    ].

-doc """
Return ancestor supervisors from root to direct parent.

For a module target with multiple instances, the result is the ordered unique
union of all their ancestor chains. A selected root returns `{ok, []}`.
""".
-spec ancestors(static_target(), t()) -> {ok, [module()]} | {error, not_found}.
ancestors(Target, #{tree := Trees}) ->
    case select_nodes(Target, Trees) of
        [] ->
            {error, not_found};
        _ ->
            Paths = lists:flatmap(fun(Tree) -> ancestors_in_node(Target, Tree, []) end, Trees),
            {ok, ordered_unique(lists:append(Paths))}
    end.

ancestors_in_node(Target, #{type := supervisor, children := Children} = Node, Ancestors) ->
    Own = ancestors_for_target(Target, Node, Ancestors),
    Next = Ancestors ++ [maps:get(module, Node)],
    Own ++ lists:flatmap(fun(C) -> ancestors_in_node(Target, C, Next) end, Children);
ancestors_in_node(Target, Node, Ancestors) ->
    ancestors_for_target(Target, Node, Ancestors).

ancestors_for_target(Target, Node, Ancestors) ->
    case matches_target(Target, Node) of
        true -> [Ancestors];
        false -> []
    end.

-doc """
Return sibling modules of the selected node or nodes.

The exact node itself is excluded by path, not by module, so another instance
using the same module remains a sibling. Module selectors aggregate siblings
across all matching instances.
""".
-spec siblings(static_target(), t()) -> {ok, [module()]} | {error, not_found}.
siblings(Target, #{tree := Trees}) ->
    case select_nodes(Target, Trees) of
        [] ->
            {error, not_found};
        _ ->
            Siblings = lists:flatmap(fun(Tree) -> siblings_in_node(Target, Tree) end, Trees),
            {ok, ordered_unique(Siblings)}
    end.

siblings_in_node(Target, #{type := supervisor, children := Children}) ->
    Direct = lists:flatmap(
        fun(Child) ->
            case matches_target(Target, Child) of
                true -> [maps:get(module, C) || C <- Children, not same_node(C, Child)];
                false -> []
            end
        end,
        Children
    ),
    Direct ++ lists:flatmap(fun(C) -> siblings_in_node(Target, C) end, Children);
siblings_in_node(_Target, _Node) ->
    [].

-doc "Render the supervision tree as indented ASCII, marking the selected target(s) with `*`.".
-spec format(static_target(), t()) -> iolist().
format(Target, #{tree := Trees}) ->
    [format_node(Target, T, 0) || T <- Trees].

-doc "Render all root supervision trees as indented ASCII, with no target marker.".
-spec format_tree(t()) -> iolist().
format_tree(#{tree := Trees}) ->
    [format_node(undefined, T, 0) || T <- Trees].

format_node(
    Target, #{type := supervisor, strategy := Strategy, children := Children} = Node, Depth
) ->
    Name = maps:get(name, Node, display_name(maps:get(module, Node))),
    Restart =
        case maps:find(restart_type, Node) of
            {ok, Value} -> [", ", display_name(Value)];
            error -> []
        end,
    Unknown =
        case maps:get(children_status, Node, known) of
            unknown -> ", children unknown";
            _ -> ""
        end,
    Anno = [" (", display_name(Strategy), Restart, Unknown, ")"],
    [
        format_prefix(Target, Node, Depth),
        Name,
        Anno,
        "\n"
        | [format_node(Target, C, Depth + 1) || C <- Children]
    ];
format_node(Target, #{type := worker, restart_type := Restart} = Node, Depth) ->
    Name = maps:get(name, Node, display_name(maps:get(module, Node))),
    [format_prefix(Target, Node, Depth), Name, " (", display_name(Restart), ")\n"].

format_prefix(Target, Node, 0) ->
    case matches_target(Target, Node) of
        true -> "* ";
        false -> ""
    end;
format_prefix(Target, Node, Depth) ->
    Marker =
        case matches_target(Target, Node) of
            true -> "* ";
            false -> "  "
        end,
    lists:duplicate((Depth - 1) * 4 + 2, $\s) ++ Marker.

-doc "Like `format/2` but writes to stdout.".
-spec print(static_target(), t()) -> ok.
print(Target, Trees) ->
    io:format("~ts", [format(Target, Trees)]).

-doc "Look up a module by its first matching registered process name (compatibility API).".
-spec find_process_by_name(string(), t()) -> {ok, module()} | {error, not_found}.
find_process_by_name(Name, #{tree := Trees}) ->
    case [maps:get(module, N) || N <- collect_nodes(Trees), maps:get(name, N, "") =:= Name] of
        [Module | _] -> {ok, Module};
        [] -> {error, not_found}
    end.

-doc """
Resolve a target without creating atoms.

A module name returns a module selector and therefore marks/aggregates all its
instances. A unique child ID returns an exact `{path, Path}` selector. Slash
separated tree paths (for example `root_sup/worker_a`) disambiguate repeated
IDs in different supervisors.
""".
-spec find_by_target(string(), t()) ->
    {ok, static_target()} | {error, not_found | {ambiguous_target, string()}}.
find_by_target(Target, #{tree := Trees}) when is_list(Target) ->
    Nodes = collect_nodes(Trees),
    PathMatches = [
        N
     || N <- Nodes,
        maps:is_key(path, N),
        path_string(maps:get(path, N)) =:= Target
    ],
    ModuleMatches = [
        N
     || N <- Nodes,
        is_atom(maps:get(module, N, undefined)),
        atom_to_list(maps:get(module, N)) =:= Target
    ],
    NameMatches = [N || N <- Nodes, maps:get(name, N, "") =:= Target],
    case {ModuleMatches, PathMatches, NameMatches} of
        {[Node | _], _, _} ->
            {ok, maps:get(module, Node)};
        {[], [Node | _], _} ->
            {ok, {path, maps:get(path, Node)}};
        {[], [], [Node]} ->
            case maps:find(path, Node) of
                {ok, Path} -> {ok, {path, Path}};
                error -> {ok, maps:get(module, Node)}
            end;
        {[], [], [_ | _]} ->
            {error, {ambiguous_target, Target}};
        _ ->
            {error, not_found}
    end.

path_string([]) ->
    "";
path_string(Path) ->
    string:join([display_name(P) || P <- Path], "/").

collect_nodes(Trees) ->
    lists:flatmap(fun collect_node/1, Trees).

collect_node(#{type := supervisor, children := Children} = Node) ->
    [Node | collect_nodes(Children)];
collect_node(Node) ->
    [Node].

select_nodes({path, Path}, Trees) ->
    [N || N <- collect_nodes(Trees), maps:get(path, N, undefined) =:= Path];
select_nodes(Module, Trees) when is_atom(Module) ->
    [N || N <- collect_nodes(Trees), maps:get(module, N, undefined) =:= Module];
select_nodes(_, _Trees) ->
    [].

matches_target(undefined, _Node) ->
    false;
matches_target({path, Path}, Node) ->
    maps:get(path, Node, undefined) =:= Path;
matches_target(Module, Node) when is_atom(Module) ->
    maps:get(module, Node, undefined) =:= Module;
matches_target(_, _Node) ->
    false.

same_node(#{path := Path}, #{path := Path}) -> true;
same_node(Node, Node) -> true;
same_node(_, _) -> false.

ordered_unique(List) ->
    ordered_unique(List, #{}, []).

ordered_unique([], _Seen, Acc) ->
    lists:reverse(Acc);
ordered_unique([Item | Rest], Seen, Acc) ->
    case maps:is_key(Item, Seen) of
        true -> ordered_unique(Rest, Seen, Acc);
        false -> ordered_unique(Rest, Seen#{Item => true}, [Item | Acc])
    end.
