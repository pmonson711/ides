defmodule IdesElixir.IntegrationTest do
  use ExUnit.Case, async: true

  @example_dir Path.expand("../../../examples/demo_app_elixir", __DIR__)

  defp parse(relative) do
    path = Path.join(@example_dir, relative)
    {:ok, result} = IdesElixir.parse_source(path)
    result
  end

  test "DemoApp is one_for_one with 3 children" do
    result = parse("lib/demo_app.ex")
    assert result.sup_flags == %{strategy: :one_for_one, intensity: 3, period: 10}

    assert Enum.map(result.children, & &1.id) ==
             [DemoApp.DbPool, DemoApp.WebSup, :cache]
  end

  test "DemoApp.WebSup is rest_for_one" do
    result = parse("lib/demo_app/web_sup.ex")
    assert result.sup_flags == %{strategy: :rest_for_one, intensity: 5, period: 30}
    assert Enum.map(result.children, & &1.id) == [DemoApp.HandlerSup, DemoApp.Router]
  end

  test "DemoApp.HandlerSup is one_for_all" do
    result = parse("lib/demo_app/handler_sup.ex")
    assert result.sup_flags == %{strategy: :one_for_all, intensity: 2, period: 15}
    assert Enum.map(result.children, & &1.id) == [DemoApp.Auth, DemoApp.Api, DemoApp.Logger]
  end

  test "DemoApp.DbPool is simple_one_for_one with default intensity" do
    result = parse("lib/demo_app/db_pool.ex")
    assert result.sup_flags == %{strategy: :simple_one_for_one, intensity: 3, period: 5}
    assert Enum.map(result.children, & &1.id) == [DemoApp.DbWorker]
  end
end
