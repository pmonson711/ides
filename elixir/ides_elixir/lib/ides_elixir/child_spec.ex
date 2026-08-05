defmodule IdesElixir.ChildSpec do
  @moduledoc "Resolve a child-spec expression into an ides child_spec map."

  alias IdesElixir.AST

  def resolve({name, _, context}, bindings)
      when is_atom(name) and (is_nil(context) or is_atom(context)) do
    case Map.fetch(bindings, name) do
      {:ok, value} -> resolve(value, bindings)
      :error -> {:error, :dynamic_child_spec}
    end
  end

  def resolve({{:., _, [mod_ref, :child_spec]}, _, [inner | opts_args]}, bindings) do
    with true <- AST.module_name(mod_ref) == Supervisor,
         {:ok, base} <- resolve(inner, bindings) do
      {:ok, apply_overrides(base, List.first(opts_args))}
    else
      _ -> {:error, :dynamic_child_spec}
    end
  end

  def resolve({:{}, _, [mod_ref, arg, opts_kw]}, _bindings) do
    case AST.module_name(mod_ref) do
      nil ->
        {:error, :dynamic_child_spec}

      mod ->
        base = %{
          id: mod,
          start: {mod, :start_link, [AST.normalise(arg)]},
          restart: :permanent,
          type: :worker
        }

        {:ok, apply_overrides(base, opts_kw)}
    end
  end

  def resolve({:{}, _, [id, start_ast, restart, _shutdown, type, _modules]}, _bindings) do
    {:ok,
     %{
       id: AST.normalise(id),
       start: start_mfa(start_ast),
       restart: AST.normalise(restart),
       type: AST.normalise(type)
     }}
  end

  def resolve({:%{}, _, fields}, _bindings) do
    {:ok,
     %{
       id: AST.normalise(Keyword.get(fields, :id, :undefined)),
       start: start_mfa(Keyword.get(fields, :start)),
       restart: AST.normalise(Keyword.get(fields, :restart, :permanent)),
       type: AST.normalise(Keyword.get(fields, :type, :worker))
     }}
  end

  def resolve({mod_ref, arg}, _bindings) do
    case AST.module_name(mod_ref) do
      nil ->
        {:error, :dynamic_child_spec}

      mod ->
        {:ok,
         %{
           id: mod,
           start: {mod, :start_link, [AST.normalise(arg)]},
           restart: :permanent,
           type: :worker
         }}
    end
  end

  def resolve(_, _), do: {:error, :dynamic_child_spec}

  defp start_mfa({:{}, _, [mod, fun, args]}) do
    {AST.module_name(mod), AST.normalise(fun), AST.normalise(args)}
  end

  defp start_mfa(_), do: {:undefined, :undefined, []}

  defp apply_overrides(spec, opts) when is_list(opts) do
    spec
    |> maybe_override(:id, Keyword.get(opts, :id))
    |> maybe_override(:restart, Keyword.get(opts, :restart))
    |> maybe_override(:type, Keyword.get(opts, :type))
  end

  defp apply_overrides(spec, _), do: spec

  defp maybe_override(spec, _key, nil), do: spec
  defp maybe_override(spec, key, value), do: Map.put(spec, key, AST.normalise(value))
end
