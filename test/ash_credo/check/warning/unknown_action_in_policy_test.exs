defmodule AshCredo.Check.Warning.UnknownActionInPolicyTest do
  use AshCredo.CheckCase, clear_cache: true

  alias AshCredo.Check.Warning.UnknownActionInPolicy

  # The resources live in `test/support/fixtures/policy_fixtures.ex`; the
  # fragment lives in `policy_fragment_fixtures.ex`:
  #
  #   * `AshCredoFixtures.Policies.Typos` - misspelt names in a condition,
  #     a list, a check, a bypass, a policy group, a module attribute, and
  #     one name in two policies.
  #   * `AshCredoFixtures.Policies.FieldTypos` - misspelt names in a field
  #     policy's condition and check.
  #   * `AshCredoFixtures.Policies.FromFragment` - a fragment contributes
  #     the misspelt name.
  #   * `AshCredoFixtures.Policies.Valid` - every form with valid names.
  #
  # Spark records the file and line of each compiled policy. The tests in
  # "in the resource's own file" hand the check the real fixture file, so
  # the recorded file matches. The other tests hand it a stub named
  # `test_file.ex`, so the check treats every policy as declared elsewhere.

  @fixture_path "test/support/fixtures/policy_fixtures.ex"

  defp run_on_fixture_file do
    run_check(UnknownActionInPolicy, File.read!(@fixture_path), __filename__: @fixture_path)
  end

  # The 1-based line of the only fixture line that contains `text`.
  defp fixture_line(text) do
    [{_line, number}] =
      @fixture_path
      |> File.stream!()
      |> Enum.with_index(1)
      |> Enum.filter(fn {line, _number} -> String.contains?(line, text) end)

    number
  end

  defp issue_for(issues, name) do
    assert [issue] = Enum.filter(issues, &(&1.message =~ "`#{name}`,"))
    issue
  end

  defp stub(module) do
    """
    defmodule #{module} do
      use Ash.Resource, domain: AshCredoFixtures.Blog
    end
    """
  end

  describe "in the resource's own file" do
    test "reports every unknown name, in declaration order, and nothing else" do
      names =
        Enum.map(
          run_on_fixture_file(),
          &(Regex.run(~r/names action `(:\w+)`/, &1.message) |> List.last())
        )

      assert names ==
               ~w(:creat :renam :destro :destroy_al :reed :updates :rename_it :from_attribute
                  :twice_named :twice_named :reads :lst :archives)
    end

    test "reports a name that two policies misspell on each policy's own line" do
      lines =
        run_on_fixture_file()
        |> Enum.filter(&(&1.message =~ "`:twice_named`,"))
        |> Enum.map(& &1.line_no)

      assert lines == [
               fixture_line("policy action(:twice_named) do"),
               fixture_line("bypass action(:twice_named) do")
             ]
    end

    test "flags a misspelt name in a policy condition on its line" do
      issue = issue_for(run_on_fixture_file(), ":creat")

      assert issue.line_no == fixture_line("policy action(:creat) do")
      assert issue.trigger == ":creat"
      assert issue.message =~ "Policy names action `:creat`"
      assert issue.message =~ "`AshCredoFixtures.Policies.Typos` does not define"
      assert issue.message =~ "Did you mean `:create`?"
      assert issue.category == :warning
    end

    test "flags only the misspelt name of a multi-line list, on the name's own line" do
      issues = run_on_fixture_file()
      issue = issue_for(issues, ":renam")

      assert issue.line_no == fixture_line("policy action([\n") + 2
      assert issue.trigger == ":renam"
      assert issue.message =~ "Did you mean `:rename`?"
      refute find_by_message(issues, "names action `:read`")
    end

    test "flags a misspelt name in forbid_if and authorize_if checks" do
      issues = run_on_fixture_file()

      forbid = issue_for(issues, ":destro")
      assert forbid.line_no == fixture_line("forbid_if action(:destro)")
      assert forbid.message =~ "Did you mean `:destroy`?"

      authorize = issue_for(issues, ":destroy_al")
      assert authorize.line_no == fixture_line(":destroy_al")
      refute find_by_message(issues, "names action `:destroy`")
    end

    test "flags a misspelt name in a bypass condition" do
      issue = issue_for(run_on_fixture_file(), ":reed")

      assert issue.line_no == fixture_line("bypass action(:reed) do")
      assert issue.message =~ "Did you mean `:read`?"
    end

    test "flags a policy_group condition once and its nested policy separately" do
      issues = run_on_fixture_file()

      assert issue_for(issues, ":updates").line_no ==
               fixture_line("policy_group action(:updates)")

      assert issue_for(issues, ":rename_it").line_no == fixture_line("policy action(:rename_it)")
    end

    test "anchors a name that reaches the policy through a module attribute on the policy line" do
      issue = issue_for(run_on_fixture_file(), ":from_attribute")

      assert issue.line_no == fixture_line("policy action(@attribute_actions) do")
      refute issue.message =~ "Did you mean"
    end

    test "flags a field policy's condition and check" do
      issues = run_on_fixture_file()

      condition = issue_for(issues, ":reads")
      assert condition.line_no == fixture_line("field_policy :title, action(:reads) do")
      assert condition.message =~ "Field policy names action `:reads`"
      assert condition.message =~ "`AshCredoFixtures.Policies.FieldTypos`"
      assert condition.message =~ "Did you mean `:read`?"

      check = issue_for(issues, ":lst")
      assert check.line_no == fixture_line("authorize_if action(:lst)")
    end

    test "reports a fragment's policy on the resource's use line and names the fragment file" do
      issue = issue_for(run_on_fixture_file(), ":archives")

      # The fixture's `use Ash.Resource` call spans lines; the moduledoc
      # that precedes it ends on the line before.
      assert issue.line_no == fixture_line("contributes a policy that names") + 3

      assert issue.message =~
               ~r/^Policy declared in `test\/support\/fixtures\/policy_fragment_fixtures\.ex:\d+` names action `:archives`/

      assert issue.message =~ "`AshCredoFixtures.Policies.FromFragment` does not define"
      assert issue.message =~ "Did you mean `:archive`?"
    end
  end

  describe "when another file declares the policy" do
    test "reports a fragment's policy on the use line" do
      assert [issue] =
               run_check(UnknownActionInPolicy, stub("AshCredoFixtures.Policies.FromFragment"))

      assert issue.line_no == 2
      assert issue.message =~ "policy_fragment_fixtures.ex:"

      assert String.ends_with?(
               issue.message,
               " names action `:archives`, which `AshCredoFixtures.Policies.FromFragment` " <>
                 "does not define, so its `action` check never matches. Did you mean `:archive`?"
             )
    end

    test "reports every unknown name on the use line when the source file is not the compiled one" do
      issues = run_check(UnknownActionInPolicy, stub("AshCredoFixtures.Policies.Typos"))

      assert sorted_lines(issues) == List.duplicate(2, 10)
      assert Enum.all?(issues, &(&1.message =~ "declared in `#{@fixture_path}:"))
    end
  end

  describe "silence" do
    test "no issue when every policy names a defined action, or a list that is not all atoms" do
      assert [] = run_check(UnknownActionInPolicy, stub("AshCredoFixtures.Policies.Valid"))
    end

    test "no issue for a resource with an authorizer and no policies" do
      assert [] = run_check(UnknownActionInPolicy, stub("AshCredoFixtures.Blog.WithAuthorizer"))
    end

    test "no issue for a resource without an authorizer" do
      assert [] = run_check(UnknownActionInPolicy, stub("AshCredoFixtures.Blog.Post"))
    end

    test "no issue for a policy without an action check" do
      assert [] =
               run_check(
                 UnknownActionInPolicy,
                 stub("AshCredoFixtures.Blog.WithAuthorizerAndPolicies")
               )
    end

    test "ignores non-Ash modules" do
      source = """
      defmodule MyApp.Utils do
        def hello, do: :world
      end
      """

      assert [] = run_check(UnknownActionInPolicy, source)
    end
  end

  test "emits a not-loadable config issue for an unknown resource" do
    assert [issue] = run_check(UnknownActionInPolicy, stub("Totally.Fake.Resource"))
    assert issue.message =~ "Could not load"
    assert issue.message =~ "Totally.Fake.Resource"
    assert issue.message =~ "UnknownActionInPolicy"
  end
end
