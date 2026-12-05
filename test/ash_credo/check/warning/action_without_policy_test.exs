defmodule AshCredo.Check.Warning.ActionWithoutPolicyTest do
  use AshCredo.CheckCase, clear_cache: true

  alias AshCredo.Check.Warning.ActionWithoutPolicy

  # The fixtures live in `test/support/fixtures/action_policy_fixtures.ex`:
  #
  #   * `AshCredoFixtures.ActionPolicies.Gaps` - four actions that no
  #     policy can apply to, next to three covered ones.
  #   * `AshCredoFixtures.ActionPolicies.Covered` - every action covered
  #     by name, type, resource or an undecidable condition.
  #   * `AshCredoFixtures.ActionPolicies.Undecidable` - one policy with an
  #     actor condition.
  #   * `AshCredoFixtures.ActionPolicies.NoPolicies` and `NoAuthorizer`.
  #   * `AshCredoFixtures.ActionPolicies.UnderDomain` - the domain holds
  #     the only policy.
  #
  # Spark records the file and line of each declared action. The tests in
  # "in the resource's own file" hand the check the real fixture file, so
  # the recorded file matches. The other tests hand it a stub named
  # `test_file.ex`, so the check treats every action as declared elsewhere.

  @fixture_path "test/support/fixtures/action_policy_fixtures.ex"
  @gaps "AshCredoFixtures.ActionPolicies.Gaps"

  defp run_on_fixture_file do
    run_check(ActionWithoutPolicy, File.read!(@fixture_path), __filename__: @fixture_path)
  end

  # The 1-based line of the first fixture line that contains `text`.
  defp fixture_line(text) do
    @fixture_path
    |> File.stream!()
    |> Enum.find_index(&String.contains?(&1, text))
    |> Kernel.+(1)
  end

  defp names(issues) do
    Enum.map(issues, &(Regex.run(~r/^Action `(:\w+)`/, &1.message) |> List.last()))
  end

  defp for_resource(issues, resource) do
    Enum.filter(issues, &(&1.message =~ "`#{resource}`"))
  end

  defp stub(module) do
    """
    defmodule #{module} do
      use Ash.Resource, domain: AshCredoFixtures.Blog
    end
    """
  end

  describe "in the resource's own file" do
    test "reports exactly the actions no policy can apply to" do
      issues = run_on_fixture_file()

      assert issues |> for_resource(@gaps) |> names() |> Enum.sort() ==
               ~w(:archive :destroy :ping :register)

      assert issues |> for_resource("AshCredoFixtures.ActionPolicies.UnderDomain") |> names() ==
               ~w(:open)

      assert issues |> names() |> Enum.sort() == ~w(:archive :destroy :open :ping :register)
    end

    test "reports a declared action on its own line with the name as trigger" do
      issues = for_resource(run_on_fixture_file(), @gaps)

      for {name, declaration} <- [
            {":register", "create :register do"},
            {":archive", "update :archive do"},
            {":ping", "action :ping, :string do"}
          ] do
        assert [issue] = Enum.filter(issues, &(&1.trigger == name))
        assert issue.line_no == fixture_line(declaration)
      end
    end

    test "states the consequence and the fix" do
      assert [issue] = Enum.filter(run_on_fixture_file(), &(&1.trigger == ":register"))

      assert issue.message ==
               "Action `:register` matches the condition of no policy of `#{@gaps}`, " <>
                 "so Ash forbids it for every actor. Add a policy whose condition covers the action."
    end

    test "reports an action that defaults defines on the resource's use line" do
      assert [issue] =
               Enum.filter(
                 for_resource(run_on_fixture_file(), @gaps),
                 &(&1.message =~ "`:destroy`")
               )

      assert issue.line_no == fixture_line("use Ash.Resource")

      assert issue.message ==
               "Action `:destroy`, defined by `defaults` or an extension, matches the condition " <>
                 "of no policy of `#{@gaps}`, so Ash forbids it for every actor. " <>
                 "Add a policy whose condition covers the action."
    end
  end

  describe "when another file declares the action" do
    test "reports every action on the use line and names the declaring file" do
      issues = run_check(ActionWithoutPolicy, stub(@gaps))

      assert issues |> names() |> Enum.sort() == ~w(:archive :destroy :ping :register)
      assert Enum.all?(issues, &(&1.line_no == 2))

      assert [issue] = Enum.filter(issues, &(&1.message =~ "`:register`"))

      assert issue.message =~
               "Action `:register`, declared in " <>
                 "`#{@fixture_path}:#{fixture_line("create :register do")}`, matches"
    end
  end

  describe "domain policies" do
    test "a domain policy covers an action the resource has no policy for" do
      issues = run_check(ActionWithoutPolicy, stub("AshCredoFixtures.ActionPolicies.UnderDomain"))

      assert names(issues) == ~w(:open)
    end
  end

  describe "silence" do
    test "no issue when a name, type, resource or undecidable condition covers each action" do
      assert [] = run_check(ActionWithoutPolicy, stub("AshCredoFixtures.ActionPolicies.Covered"))
    end

    test "no issue when the only policy depends on the actor" do
      assert [] =
               run_check(ActionWithoutPolicy, stub("AshCredoFixtures.ActionPolicies.Undecidable"))
    end

    test "no issue for a resource with an authorizer and no policies" do
      assert [] =
               run_check(ActionWithoutPolicy, stub("AshCredoFixtures.ActionPolicies.NoPolicies"))
    end

    test "no issue for a resource without an authorizer" do
      assert [] =
               run_check(
                 ActionWithoutPolicy,
                 stub("AshCredoFixtures.ActionPolicies.NoAuthorizer")
               )
    end

    test "ignores non-Ash modules" do
      source = """
      defmodule MyApp.Utils do
        def hello, do: :world
      end
      """

      assert [] = run_check(ActionWithoutPolicy, source)
    end
  end

  test "emits a not-loadable config issue for an unknown resource" do
    assert [issue] = run_check(ActionWithoutPolicy, stub("Totally.Fake.Resource"))
    assert issue.message =~ "Could not load"
    assert issue.message =~ "Totally.Fake.Resource"
    assert issue.message =~ "ActionWithoutPolicy"
  end
end
