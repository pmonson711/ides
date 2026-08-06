defmodule IdesElixir.BeamReader do
  @moduledoc "Read an Elixir-compiled .beam file and extract normalized module info."

  def read(path) do
    with {:ok, {_mod, chunks}} <- :beam_lib.chunks(String.to_charlist(path), [:debug_info]),
         {:ok, metadata} <- extract_metadata(chunks) do
      {:ok, build(metadata)}
    else
      {:error, :beam_lib, _reason} -> {:error, :not_a_beam}
      {:error, :not_elixir_beam} = error -> error
    end
  end

  defp extract_metadata(chunks) do
    case Keyword.get(chunks, :debug_info) do
      {:debug_info_v1, :elixir_erl, inner} when tuple_size(inner) >= 2 ->
        {:elixir_v1, metadata} = {elem(inner, 0), elem(inner, 1)}
        {:ok, metadata}

      _ ->
        {:error, :not_elixir_beam}
    end
  end

  defp build(metadata) do
    %{
      module: metadata[:module],
      supervisor?: supervisor?(metadata[:attributes]),
      init_body: find_init_body(metadata[:definitions])
    }
  end

  defp supervisor?(attributes) do
    case Keyword.get(attributes, :behaviour) do
      b when b in [Supervisor, [Supervisor]] -> true
      list when is_list(list) -> Supervisor in list
      _ -> false
    end
  end

  defp find_init_body(definitions) do
    Enum.find_value(definitions, fn
      {{:init, 1}, _kind, _meta, [{_clause_meta, _args, _guards, body}]} -> body
      _ -> nil
    end)
  end
end
