defmodule IdesElixir.SourceReaderTest do
  use ExUnit.Case, async: true

  alias IdesElixir.SourceReader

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
        %{id: :cache, start: {Cache, :start_link, []}, restart: :permanent, type: :worker}
      ]

      Supervisor.init(children, strategy: :one_for_all, max_restarts: 5, max_seconds: 60)
    end
  end
  """

  @worker_source """
  defmodule Test.Worker do
    use GenServer

    def start_link(opts) do
      GenServer.start_link(__MODULE__, opts, name: __MODULE__)
    end

    @impl true
    def init(opts), do: {:ok, opts}
  end
  """

  test "detects use Supervisor and extracts init body" do
    assert {:ok, info} = SourceReader.read(@supervisor_source)
    assert info.module == Test.Sup
    assert info.supervisor? == true
    assert {:__block__, _, _} = info.init_body
  end

  test "marks GenServer modules as not supervisors" do
    assert {:ok, info} = SourceReader.read(@worker_source)
    assert info.supervisor? == false
  end

  test "accepts a file path" do
    path =
      Path.join(System.tmp_dir!(), "ides_reader_test_#{System.unique_integer([:positive])}.ex")

    File.write!(path, @supervisor_source)
    on_exit(fn -> File.rm!(path) end)

    assert {:ok, info} = SourceReader.read(path)
    assert info.module == Test.Sup
  end

  test "returns no_defmodule for non-module source" do
    assert SourceReader.read("x = 1") == {:error, :no_defmodule}
  end

  test "handles malformed source" do
    assert {:error, _} = SourceReader.read("defmodule")
  end
end
