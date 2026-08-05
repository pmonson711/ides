defmodule IdesElixir.SupFlagsTest do
  use ExUnit.Case, async: true

  alias IdesElixir.SupFlags

  test "resolves full opts keyword" do
    opts = [strategy: :one_for_all, max_restarts: 5, max_seconds: 60]

    assert SupFlags.resolve(opts, %{}) ==
             {:ok, %{strategy: :one_for_all, intensity: 5, period: 60}}
  end

  test "defaults missing opts" do
    assert SupFlags.resolve([], %{}) ==
             {:ok, %{strategy: :one_for_one, intensity: 3, period: 5}}
  end

  test "supports all four strategies" do
    for strategy <- [:one_for_one, :one_for_all, :rest_for_one, :simple_one_for_one] do
      assert SupFlags.resolve([strategy: strategy], %{}) ==
               {:ok, %{strategy: strategy, intensity: 3, period: 5}}
    end
  end

  test "falls back to defaults on invalid strategy" do
    assert SupFlags.resolve([strategy: :bogus], %{}) ==
             {:ok, %{strategy: :one_for_one, intensity: 3, period: 5}}
  end

  test "resolves a variable-bound opts list" do
    opts = {:opts, [], nil}
    bindings = %{opts: [strategy: :rest_for_one, max_restarts: 1, max_seconds: 2]}

    assert SupFlags.resolve(opts, bindings) ==
             {:ok, %{strategy: :rest_for_one, intensity: 1, period: 2}}
  end

  test "returns dynamic_opts for unbound variable" do
    assert SupFlags.resolve({:opts, [], nil}, %{}) == {:error, :dynamic_opts}
  end

  test "returns dynamic_opts for non-keyword expression" do
    assert SupFlags.resolve({:application, [], [:get_env, [:my_app, :opts]]}, %{}) ==
             {:error, :dynamic_opts}
  end
end
