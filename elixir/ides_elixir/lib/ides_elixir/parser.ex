defmodule IdesElixir.Parser do
  @moduledoc "Analyze a supervisor module's init/1 body for sup flags and child specs."

  alias IdesElixir.{AST, ChildSpec, SupFlags}

  def parse(%{supervisor?: false}), do: {:error, :not_a_supervisor}
  def parse(%{init_body: nil}), do: {:error, :no_init}

  def parse(%{init_body: body}) do
    exprs = AST.block_exprs(body)

    case find_supervisor_init(exprs) do
      nil ->
        {:error, :no_supervisor_init}

      {children_expr, opts_expr} ->
        bindings = collect_bindings(exprs)

        with {:ok, children} <- resolve_children(children_expr, bindings),
             {:ok, sup_flags} <- SupFlags.resolve(opts_expr, bindings) do
          {:ok, %{sup_flags: sup_flags, children: children}}
        end
    end
  end

  defp find_supervisor_init(exprs) do
    Enum.find_value(exprs, fn
      {{:., _, [mod_ref, :init]}, _, [children, opts]} ->
        if AST.module_name(mod_ref) == Supervisor, do: {children, opts}

      _ ->
        nil
    end)
  end

  defp collect_bindings(exprs) do
    Enum.reduce(exprs, %{}, fn
      {:=, _, [{name, _, context}, value]}, acc
      when is_atom(name) and (is_nil(context) or is_atom(context)) ->
        Map.put(acc, name, value)

      _, acc ->
        acc
    end)
  end

  defp resolve_children(list, bindings) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn child_ast, {:ok, acc} ->
      case ChildSpec.resolve(child_ast, bindings) do
        {:ok, spec} -> {:cont, {:ok, [spec | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, specs} -> {:ok, Enum.reverse(specs)}
      error -> error
    end
  end

  defp resolve_children({name, _, context}, bindings)
       when is_atom(name) and (is_nil(context) or is_atom(context)) do
    case Map.fetch(bindings, name) do
      {:ok, value} -> resolve_children(value, bindings)
      :error -> {:error, :dynamic_children}
    end
  end

  defp resolve_children(_, _), do: {:error, :dynamic_children}
end
