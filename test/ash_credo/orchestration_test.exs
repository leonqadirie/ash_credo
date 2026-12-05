defmodule AshCredo.OrchestrationTest do
  use AshCredo.CheckCase, clear_cache: true

  alias AshCredo.Orchestration

  describe "with_unique_not_loadable/2" do
    test "builds the issue the first time a module is seen and nothing after that" do
      build = fn -> :issue end

      assert Orchestration.with_unique_not_loadable(Some.Unloadable, build) == [:issue]
      assert Orchestration.with_unique_not_loadable(Some.Unloadable, build) == []
      assert Orchestration.with_unique_not_loadable(Another.Unloadable, build) == [:issue]
    end
  end
end
