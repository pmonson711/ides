defmodule IdesElixir.SourceReader do
  @moduledoc "Parse an .ex source file or string into normalized module info."

  alias IdesElixir.AST

  def read(input) do
    source = if File.regular?(input), do: File.read!(input), else: input

    with {:ok, form} <- Code.string_to_quoted(source) do
      extract_module(form)
    end
  end

  defp extract_module({:defmodule, _, [alias_form, [do: body]]}) do
    {:ok, build(alias_form, body)}
  end

  defp extract_module({:__block__, _, forms}) do
    case Enum.find(forms, &match?({:defmodule, _, _}, &1)) do
      {:defmodule, _, [alias_form, [do: body]]} -> {:ok, build(alias_form, body)}
      nil -> {:error, :no_defmodule}
    end
  end

  defp extract_module(_), do: {:error, :no_defmodule}

  defp build(alias_form, body) do
    body_exprs = AST.block_exprs(body)

    %{
      module: AST.module_name(alias_form),
      supervisor?: Enum.any?(body_exprs, &use_supervisor?/1),
      init_body: find_init_body(body_exprs)
    }
  end

  defp use_supervisor?({:use, _, [target | _]}), do: AST.module_name(target) == Supervisor
  defp use_supervisor?(_), do: false

  defp find_init_body(exprs) do
    case Enum.find(exprs, &init_def?/1) do
      {:def, _, [{:init, _, [_]}, [do: body]]} -> body
      _ -> nil
    end
  end

  defp init_def?({:def, _, [{:init, _, [_]}, _]}), do: true
  defp init_def?(_), do: false
end
