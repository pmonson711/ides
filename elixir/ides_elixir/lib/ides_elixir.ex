defmodule IdesElixir do
  @moduledoc """
  Static analysis of Elixir supervisor modules.

  Parses Elixir source (or Elixir-compiled BEAM files) to extract supervision
  information without running code, mirroring the Erlang `ides_static_parse`
  output shapes.

      iex> IdesElixir.parse_source("defmodule MySup do ... end")
      {:ok, %{sup_flags: %{strategy: :one_for_one, intensity: 3, period: 5},
              children: [%{id: MyWorker, start: {MyWorker, :start_link, [[]]}, restart: :permanent, type: :worker}]}}
  """

  def parse_source(input) do
    with {:ok, module_info} <- IdesElixir.SourceReader.read(input) do
      IdesElixir.Parser.parse(module_info)
    end
  end

  def parse_beam(path) do
    with {:ok, module_info} <- IdesElixir.BeamReader.read(path) do
      IdesElixir.Parser.parse(module_info)
    end
  end
end
