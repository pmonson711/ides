defmodule IdesElixir.SupFlags do
  @moduledoc "Resolve the opts keyword from Supervisor.init/2 into ides sup_flags."

  alias IdesElixir.AST

  @valid_strategies [:one_for_one, :one_for_all, :rest_for_one, :simple_one_for_one]

  def resolve(opts_ast, bindings) do
    with {:ok, kw} <- resolve_opts(opts_ast, bindings),
         {:ok, strategy} <- resolve_strategy(kw),
         {:ok, intensity} <- resolve_pos_int(kw, :max_restarts, 3),
         {:ok, period} <- resolve_pos_int(kw, :max_seconds, 5) do
      {:ok, %{strategy: strategy, intensity: intensity, period: period}}
    else
      {:error, :dynamic_opts} -> {:error, :dynamic_opts}
      {:error, _} -> {:error, :dynamic_opts}
    end
  end

  defp resolve_opts(list, _bindings) when is_list(list), do: {:ok, list}

  defp resolve_opts({name, _, _} = var, bindings) do
    if AST.var?(var) do
      case Map.fetch(bindings, name) do
        {:ok, value} -> resolve_opts(value, bindings)
        :error -> {:error, :dynamic_opts}
      end
    else
      {:error, :dynamic_opts}
    end
  end

  defp resolve_opts(_, _), do: {:error, :dynamic_opts}

  defp resolve_strategy(kw) do
    case Keyword.get(kw, :strategy) do
      strategy when strategy in @valid_strategies -> {:ok, strategy}
      _ -> {:ok, :one_for_one}
    end
  end

  defp resolve_pos_int(kw, key, default) do
    case Keyword.get(kw, key) do
      n when is_integer(n) and n > 0 -> {:ok, n}
      _ -> {:ok, default}
    end
  end
end
