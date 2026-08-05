defmodule IdesElixir.AST do
  @moduledoc "Shared helpers for working with Elixir quoted expressions."

  def module_name({:__aliases__, _, parts}) do
    Module.concat(parts)
  end

  def module_name(mod) when is_atom(mod) do
    if String.starts_with?(Atom.to_string(mod), "Elixir."), do: mod, else: nil
  end

  def module_name(_), do: nil

  def block_exprs({:__block__, _, exprs}), do: exprs
  def block_exprs(expr), do: [expr]

  def normalise({:__aliases__, _, parts}), do: Module.concat(parts)
  def normalise({:__block__, _, [expr]}), do: normalise(expr)
  def normalise({:{}, _, elems}), do: List.to_tuple(Enum.map(elems, &normalise/1))

  def normalise({:%{}, _, fields}),
    do: Map.new(fields, fn {k, v} -> {normalise(k), normalise(v)} end)

  def normalise(list) when is_list(list), do: Enum.map(list, &normalise/1)
  def normalise({a, b}), do: {normalise(a), normalise(b)}
  def normalise(lit) when is_atom(lit) or is_binary(lit) or is_number(lit), do: lit
  def normalise(other), do: {:dynamic, other}

  def var_name({name, _, _}) when is_atom(name), do: name

  def var?({name, _, context}) when is_atom(name) and (is_nil(context) or is_atom(context)) do
    true
  end

  def var?(_), do: false
end
