defmodule IdesElixir.BeamReaderTest do
  use ExUnit.Case, async: true

  alias IdesElixir.BeamReader

  defp compile_to_beam(source, name) do
    previous = Code.compiler_options(debug_info: true)

    try do
      [{_mod, binary} | _] = Code.compile_string(source, name)
      path = Path.join(System.tmp_dir!(), "#{name}_#{System.unique_integer([:positive])}.beam")
      File.write!(path, binary)
      on_exit(fn -> File.rm!(path) end)
      path
    after
      Code.compiler_options(previous)
    end
  end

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

  test "extracts module info from an Elixir supervisor beam" do
    path = compile_to_beam(@supervisor_source, "beam_reader_sup")
    assert {:ok, info} = BeamReader.read(path)
    assert info.module == Test.Sup
    assert info.supervisor? == true
    assert {:__block__, _, _} = info.init_body
  end

  test "marks GenServer beams as not supervisors" do
    source = """
    defmodule Test.Worker do
      use GenServer
      def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
      @impl true
      def init(opts), do: {:ok, opts}
    end
    """

    path = compile_to_beam(source, "beam_reader_worker")
    assert {:ok, info} = BeamReader.read(path)
    assert info.supervisor? == false
  end

  test "returns not_elixir_beam for a non-Elixir beam" do
    mod = "beam_reader_erl_#{System.unique_integer([:positive])}"
    erl_src = Path.join(System.tmp_dir!(), "#{mod}.erl")
    File.write!(erl_src, "-module(#{mod}).\n-export([init/1]).\ninit(_) -> ok.\n")
    on_exit(fn -> File.rm!(erl_src) end)
    path = String.replace(erl_src, ".erl", ".beam")
    on_exit(fn -> File.rm(path) end)
    {_, 0} = System.cmd("erlc", ["-o", Path.dirname(path), erl_src])

    assert BeamReader.read(path) == {:error, :not_elixir_beam}
  end

  test "returns not_a_beam for a missing file" do
    assert BeamReader.read("/nonexistent/foo.beam") == {:error, :not_a_beam}
  end
end
