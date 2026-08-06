defmodule IdesElixir.ChildSpecTest do
  use ExUnit.Case, async: true

  alias IdesElixir.ChildSpec

  describe "{Module, arg} shorthand" do
    test "source form (alias AST)" do
      child = {{:__aliases__, [], [:Test, :Worker]}, [port: 4000]}

      assert ChildSpec.resolve(child, %{}) ==
               {:ok,
                %{
                  id: Test.Worker,
                  start: {Test.Worker, :start_link, [[port: 4000]]},
                  restart: :permanent,
                  type: :worker
                }}
    end

    test "beam form (module atom)" do
      child = {Test.Worker, []}

      assert ChildSpec.resolve(child, %{}) ==
               {:ok,
                %{
                  id: Test.Worker,
                  start: {Test.Worker, :start_link, [[]]},
                  restart: :permanent,
                  type: :worker
                }}
    end
  end

  describe "{Module, arg, opts} shorthand" do
    test "applies id, restart, and type overrides" do
      child =
        {:{}, [],
         [
           {:__aliases__, [], [:Test, :Worker]},
           [],
           [id: :my_worker, restart: :transient, type: :worker]
         ]}

      assert ChildSpec.resolve(child, %{}) ==
               {:ok,
                %{
                  id: :my_worker,
                  start: {Test.Worker, :start_link, [[]]},
                  restart: :transient,
                  type: :worker
                }}
    end
  end

  describe "Supervisor.child_spec/2" do
    test "source form with overrides" do
      child =
        {{:., [], [{:__aliases__, [], [:Supervisor]}, :child_spec]}, [],
         [{{:__aliases__, [], [:Test, :Server]}, []}, [id: :server, restart: :transient]]}

      assert ChildSpec.resolve(child, %{}) ==
               {:ok,
                %{
                  id: :server,
                  start: {Test.Server, :start_link, [[]]},
                  restart: :transient,
                  type: :worker
                }}
    end

    test "beam form (module atoms)" do
      child =
        {{:., [], [Supervisor, :child_spec]}, [], [{Test.Server, []}, [restart: :temporary]]}

      assert ChildSpec.resolve(child, %{}) ==
               {:ok,
                %{
                  id: Test.Server,
                  start: {Test.Server, :start_link, [[]]},
                  restart: :temporary,
                  type: :worker
                }}
    end
  end

  describe "map form" do
    test "extracts id, start, restart, type" do
      child =
        {:%{}, [],
         [
           id: :cache,
           start: {:{}, [], [{:__aliases__, [], [:Cache]}, :start_link, []]},
           restart: :permanent,
           type: :worker
         ]}

      assert ChildSpec.resolve(child, %{}) ==
               {:ok,
                %{
                  id: :cache,
                  start: {Cache, :start_link, []},
                  restart: :permanent,
                  type: :worker
                }}
    end

    test "defaults when keys missing" do
      child = {:%{}, [], [id: :cache, start: {:{}, [], [Cache, :start_link, []]}]}

      assert ChildSpec.resolve(child, %{}) ==
               {:ok,
                %{id: :cache, start: {Cache, :start_link, []}, restart: :permanent, type: :worker}}
    end
  end

  describe "full tuple form" do
    test "parses 6-tuple" do
      child =
        {:{}, [],
         [
           :my_worker,
           {:{}, [], [Test.Worker, :start_link, []]},
           :permanent,
           5000,
           :worker,
           [Test.Worker]
         ]}

      assert ChildSpec.resolve(child, %{}) ==
               {:ok,
                %{
                  id: :my_worker,
                  start: {Test.Worker, :start_link, []},
                  restart: :permanent,
                  type: :worker
                }}
    end
  end

  describe "variable-bound" do
    test "resolves via bindings" do
      child = {:child_spec, [], nil}
      bindings = %{child_spec: {Test.Worker, []}}
      assert ChildSpec.resolve(child, bindings) == ChildSpec.resolve({Test.Worker, []}, %{})
    end
  end

  describe "unresolvable" do
    test "returns dynamic_child_spec for calls" do
      child = {{:., [], [MyApp, :build_spec]}, [], [1]}
      assert ChildSpec.resolve(child, %{}) == {:error, :dynamic_child_spec}
    end

    test "returns dynamic_child_spec for unbound variables" do
      assert ChildSpec.resolve({:child_spec, [], nil}, %{}) == {:error, :dynamic_child_spec}
    end
  end

  describe "unresolvable child components" do
    test "returns dynamic_child_spec when {Module, arg} arg is a variable" do
      child = {{:__aliases__, [], [:Leak, :Worker]}, {:opts, [], nil}}
      assert ChildSpec.resolve(child, %{}) == {:error, :dynamic_child_spec}
    end

    test "returns dynamic_child_spec when beam-form {Module, arg} arg is a variable" do
      child = {Leak.Worker, {:opts, [], nil}}
      assert ChildSpec.resolve(child, %{}) == {:error, :dynamic_child_spec}
    end

    test "returns dynamic_child_spec when {Module, arg, opts} arg is a variable" do
      child = {:{}, [], [{:__aliases__, [], [:Leak, :Worker]}, {:opts, [], nil}, []]}
      assert ChildSpec.resolve(child, %{}) == {:error, :dynamic_child_spec}
    end

    test "returns dynamic_child_spec when a map id is a variable" do
      child = {:%{}, [], [id: {:my_id, [], nil}, start: {:{}, [], [Cache, :start_link, []]}]}
      assert ChildSpec.resolve(child, %{}) == {:error, :dynamic_child_spec}
    end

    test "returns dynamic_child_spec when a map start args are a variable" do
      child = {:%{}, [], [id: :cache, start: {:{}, [], [Cache, :start_link, {:args, [], nil}]}]}
      assert ChildSpec.resolve(child, %{}) == {:error, :dynamic_child_spec}
    end

    test "returns dynamic_child_spec when a 6-tuple restart is a variable" do
      child =
        {:{}, [],
         [
           :my_worker,
           {:{}, [], [Test.Worker, :start_link, []]},
           {:restart, [], nil},
           5000,
           :worker,
           [Test.Worker]
         ]}

      assert ChildSpec.resolve(child, %{}) == {:error, :dynamic_child_spec}
    end

    test "returns dynamic_child_spec when a child_spec/2 override id is a variable" do
      child =
        {{:., [], [{:__aliases__, [], [:Supervisor]}, :child_spec]}, [],
         [{{:__aliases__, [], [:Test, :Server]}, []}, [id: {:server, [], nil}]]}

      assert ChildSpec.resolve(child, %{}) == {:error, :dynamic_child_spec}
    end
  end
end
