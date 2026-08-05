defmodule IdesElixir.ParserTest do
  use ExUnit.Case, async: true

  alias IdesElixir.Parser

  defp source_info(source) do
    {:ok, info} = IdesElixir.SourceReader.read(source)
    info
  end

  test "parses a full supervisor module" do
    info =
      source_info("""
      defmodule Test.Sup do
        use Supervisor
        def init(_) do
          children = [
            {Test.Worker, []},
            %{id: :cache, start: {Cache, :start_link, []}, restart: :permanent, type: :worker}
          ]
          Supervisor.init(children, strategy: :one_for_all, max_restarts: 5, max_seconds: 60)
        end
      end
      """)

    assert {:ok, result} = Parser.parse(info)
    assert result.sup_flags == %{strategy: :one_for_all, intensity: 5, period: 60}

    assert result.children == [
             %{
               id: Test.Worker,
               start: {Test.Worker, :start_link, [[]]},
               restart: :permanent,
               type: :worker
             },
             %{
               id: :cache,
               start: {Cache, :start_link, []},
               restart: :permanent,
               type: :worker
             }
           ]
  end

  test "returns not_a_supervisor for GenServer module" do
    info =
      source_info("""
      defmodule Test.Worker do
        use GenServer
        def init(opts), do: {:ok, opts}
      end
      """)

    assert Parser.parse(info) == {:error, :not_a_supervisor}
  end

  test "returns no_init when init/1 missing" do
    info =
      source_info("""
      defmodule Test.Sup do
        use Supervisor
        def start_link(_), do: Supervisor.start_link(__MODULE__, [])
      end
      """)

    assert Parser.parse(info) == {:error, :no_init}
  end

  test "returns no_supervisor_init when init/1 does not call Supervisor.init" do
    info =
      source_info("""
      defmodule Test.Sup do
        use Supervisor
        def init(_), do: {:ok, {[], strategy: :one_for_one}}
      end
      """)

    assert Parser.parse(info) == {:error, :no_supervisor_init}
  end

  test "returns dynamic_children when children built from a call" do
    info =
      source_info("""
      defmodule Test.Sup do
        use Supervisor
        def init(_) do
          children = build_children()
          Supervisor.init(children, strategy: :one_for_one)
        end
        defp build_children, do: []
      end
      """)

    assert Parser.parse(info) == {:error, :dynamic_children}
  end

  test "returns dynamic_child_spec when a child spec is unresolvable" do
    info =
      source_info("""
      defmodule Test.Sup do
        use Supervisor
        def init(_) do
          children = [{Test.Worker, []}, build_spec()]
          Supervisor.init(children, strategy: :one_for_one)
        end
        defp build_spec, do: %{id: :x, start: {X, :start_link, []}}
      end
      """)

    assert Parser.parse(info) == {:error, :dynamic_child_spec}
  end

  test "returns dynamic_opts when opts come from a call" do
    info =
      source_info("""
      defmodule Test.Sup do
        use Supervisor
        def init(_) do
          children = []
          Supervisor.init(children, build_opts())
        end
        defp build_opts, do: [strategy: :one_for_one]
      end
      """)

    assert Parser.parse(info) == {:error, :dynamic_opts}
  end
end
