defmodule IdesElixirTest do
  use ExUnit.Case, async: true

  Code.compiler_options(debug_info: true)

  @supervisor_source """
  defmodule Test.Sup do
    use Supervisor

    def start_link(init_arg) do
      Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
    end

    @impl true
    def init(_init_arg) do
      children = [
        {Test.Worker, [port: 4000]},
        Supervisor.child_spec({Test.Server, []}, id: :server, restart: :transient),
        %{id: :cache, start: {Cache, :start_link, []}, restart: :permanent, type: :worker}
      ]

      Supervisor.init(children, strategy: :one_for_all, max_restarts: 5, max_seconds: 60)
    end
  end
  """

  test "parse_source/1 extracts sup flags and children" do
    assert {:ok, result} = IdesElixir.parse_source(@supervisor_source)
    assert result.sup_flags == %{strategy: :one_for_all, intensity: 5, period: 60}

    assert result.children == [
             %{
               id: Test.Worker,
               start: {Test.Worker, :start_link, [[port: 4000]]},
               restart: :permanent,
               type: :worker
             },
             %{
               id: :server,
               start: {Test.Server, :start_link, [[]]},
               restart: :transient,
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

  test "parse_source/1 accepts a file path" do
    path = Path.join(System.tmp_dir!(), "ides_api_test_#{System.unique_integer([:positive])}.ex")
    File.write!(path, @supervisor_source)
    on_exit(fn -> File.rm!(path) end)

    assert {:ok, result} = IdesElixir.parse_source(path)
    assert result.sup_flags.strategy == :one_for_all
  end

  test "parse_source/1 propagates errors" do
    assert {:error, :no_defmodule} = IdesElixir.parse_source("x = 1")

    assert {:error, :not_a_supervisor} =
             IdesElixir.parse_source("defmodule X.Worker do\n  use GenServer\nend")
  end

  test "parse_source/1 returns dynamic_child_spec when a child arg is a binding" do
    source = """
    defmodule Test.DynamicChild do
      use Supervisor

      def init(_arg) do
        opts = [port: 4000]
        children = [{Test.DynamicWorker, opts}]
        Supervisor.init(children, strategy: :one_for_one)
      end
    end
    """

    assert {:error, :dynamic_child_spec} = IdesElixir.parse_source(source)
  end

  test "parse_beam/1 extracts sup flags and children from a compiled module" do
    source = """
    defmodule Test.BeamSup do
      use Supervisor

      def start_link(init_arg) do
        Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
      end

      @impl true
      def init(_init_arg) do
        children = [
          {Test.BeamWorker, [port: 4000]},
          Supervisor.child_spec({Test.BeamServer, []}, id: :server, restart: :transient)
        ]

        Supervisor.init(children, strategy: :rest_for_one, max_restarts: 1, max_seconds: 30)
      end
    end

    defmodule Test.BeamWorker do
      use GenServer
      def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
      @impl true
      def init(opts), do: {:ok, opts}
    end

    defmodule Test.BeamServer do
      use GenServer
      def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
      @impl true
      def init(opts), do: {:ok, opts}
    end
    """

    [{_mod, binary} | _] = Code.compile_string(source, "beam_api_sup")
    path = Path.join(System.tmp_dir!(), "beam_api_#{System.unique_integer([:positive])}.beam")
    File.write!(path, binary)
    on_exit(fn -> File.rm!(path) end)

    assert {:ok, result} = IdesElixir.parse_beam(path)
    assert result.sup_flags == %{strategy: :rest_for_one, intensity: 1, period: 30}

    assert result.children == [
             %{
               id: Test.BeamWorker,
               start: {Test.BeamWorker, :start_link, [[port: 4000]]},
               restart: :permanent,
               type: :worker
             },
             %{
               id: :server,
               start: {Test.BeamServer, :start_link, [[]]},
               restart: :transient,
               type: :worker
             }
           ]
  end
end
