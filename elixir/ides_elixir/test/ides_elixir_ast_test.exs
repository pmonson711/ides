defmodule IdesElixir.ASTTest do
  use ExUnit.Case, async: true

  alias IdesElixir.AST

  describe "module_name/1" do
    test "expands alias AST tuples" do
      assert AST.module_name({:__aliases__, [], [:Test, :Worker]}) == Test.Worker
      assert AST.module_name({:__aliases__, [], [:Supervisor]}) == Supervisor
    end

    test "passes through module atoms" do
      assert AST.module_name(Test.Worker) == Test.Worker
      assert AST.module_name(Supervisor) == Supervisor
    end

    test "returns nil for non-module expressions" do
      assert AST.module_name({:children, [], nil}) == nil
      assert AST.module_name(:strategy) == nil
      assert AST.module_name({:., [], [Supervisor, :init]}) == nil
    end
  end

  describe "block_exprs/1" do
    test "unwraps a block" do
      assert AST.block_exprs({:__block__, [], [1, 2]}) == [1, 2]
    end

    test "wraps a single expression" do
      assert AST.block_exprs(42) == [42]
    end
  end

  describe "normalise/1" do
    test "leaves literals alone" do
      assert AST.normalise(:one_for_one) == :one_for_one
      assert AST.normalise(5) == 5
      assert AST.normalise("string") == "string"
      assert AST.normalise([1, 2]) == [1, 2]
      assert AST.normalise(port: 4000) == [port: 4000]
    end

    test "expands aliases" do
      assert AST.normalise({:__aliases__, [], [:Test, :Worker]}) == Test.Worker
    end

    test "converts tuple AST" do
      assert AST.normalise({:{}, [], [Test, :start_link, []]}) == {Test, :start_link, []}
    end

    test "converts map AST" do
      assert AST.normalise({:%{}, [], [id: :cache]}) == %{id: :cache}
    end

    test "marks non-literals as dynamic" do
      assert {:dynamic, _} = AST.normalise({:children, [], nil})
      assert {:dynamic, _} = AST.normalise({{:., [], [Test, :f]}, [], [1]})
    end
  end

  describe "var helpers" do
    test "var_name/1" do
      assert AST.var_name({:children, [], nil}) == :children
    end

    test "var?/1" do
      assert AST.var?({:children, [], nil})
      refute AST.var?(42)
      refute AST.var?({:{}, [], [1, 2]})
    end
  end
end
