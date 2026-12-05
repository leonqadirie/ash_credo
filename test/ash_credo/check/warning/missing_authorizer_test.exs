defmodule AshCredo.Check.Warning.MissingAuthorizerTest do
  use AshCredo.CheckCase, clear_cache: true

  alias AshCredo.Check.Warning.MissingAuthorizer

  # The domain `AshCredoFixtures.Authorizers` lives in
  # `test/support/fixtures/authorizer_fixtures.ex`. It registers, in order:
  #
  #   * `Guarded` - declares an authorizer.
  #   * `Open` and `OpenWithInterface` - no authorizer, registered in the
  #     domain's own `resources` block.
  #   * `NoActions` - no authorizer and no actions.
  #   * `ViaFragment` - no authorizer, registered by a fragment in
  #     `authorizer_fragment_fixtures.ex`.
  #   * `Generated` - no authorizer, registered by a transformer, so Spark
  #     records no source location for it.
  #
  # Spark records the file and line of each `resource` entry. The tests in
  # "in the domain's own file" hand the check the real fixture file, so the
  # recorded file matches. The other tests hand it a stub named
  # `test_file.ex`, so the check treats every entry as registered elsewhere.
  #
  # The fixture file sits under `test/`, which the default `excluded_paths`
  # skips, so the tests that read it pass `excluded_paths: []`.

  @fixture_path "test/support/fixtures/authorizer_fixtures.ex"
  @fragment_path "test/support/fixtures/authorizer_fragment_fixtures.ex"

  @consequence "has no authorizer, so Ash runs none of its actions through authorization. " <>
                 "Add an authorizer such as `Ash.Policy.Authorizer`, or list the resource in " <>
                 "`excluded_resources`."

  defp run_on_fixture_file(params \\ []) do
    params = Keyword.merge([excluded_paths: [], __filename__: @fixture_path], params)
    run_check(MissingAuthorizer, File.read!(@fixture_path), params)
  end

  # The 1-based line of the only fixture line that contains `text`.
  defp fixture_line(path \\ @fixture_path, text) do
    [{_line, number}] =
      path
      |> File.stream!()
      |> Enum.with_index(1)
      |> Enum.filter(fn {line, _number} -> String.contains?(line, text) end)

    number
  end

  defp flagged(issues) do
    Enum.map(
      issues,
      &(Regex.run(~r/^Resource `AshCredoFixtures\.Authorizers\.(\w+)`/, &1.message)
        |> List.last())
    )
  end

  defp issue_for(issues, name) do
    assert [issue] =
             Enum.filter(issues, &(&1.message =~ "`AshCredoFixtures.Authorizers.#{name}`"))

    issue
  end

  defp stub(module) do
    """
    defmodule #{module} do
      use Ash.Domain
    end
    """
  end

  describe "in the domain's own file" do
    test "flags every resource without an authorizer, in registration order, and nothing else" do
      assert flagged(run_on_fixture_file()) == ~w(Open OpenWithInterface ViaFragment Generated)
    end

    test "reports a resource on the line that registers it" do
      issue = issue_for(run_on_fixture_file(), "Open")

      assert issue.line_no == fixture_line("resource AshCredoFixtures.Authorizers.Open\n")
      assert issue.trigger == "AshCredoFixtures.Authorizers.Open"
      assert issue.message == "Resource `AshCredoFixtures.Authorizers.Open` " <> @consequence
      assert issue.category == :warning
    end

    test "reports a resource registered with a do block on its resource line" do
      issue = issue_for(run_on_fixture_file(), "OpenWithInterface")

      assert issue.line_no ==
               fixture_line("resource AshCredoFixtures.Authorizers.OpenWithInterface do")
    end

    test "reports a fragment's resource on the domain's use line and names the fragment file" do
      issue = issue_for(run_on_fixture_file(), "ViaFragment")

      fragment_line =
        fixture_line(@fragment_path, "resource AshCredoFixtures.Authorizers.ViaFragment")

      assert issue.line_no == fixture_line("use Ash.Domain,")

      assert issue.message ==
               "Resource `AshCredoFixtures.Authorizers.ViaFragment`, registered in " <>
                 "`#{@fragment_path}:#{fragment_line}`, " <> @consequence
    end

    test "reports a resource without a recorded location on the domain's use line" do
      issue = issue_for(run_on_fixture_file(), "Generated")

      assert issue.line_no == fixture_line("use Ash.Domain,")

      assert issue.message ==
               "Resource `AshCredoFixtures.Authorizers.Generated`, registered by a fragment " <>
                 "or extension, " <> @consequence
    end
  end

  describe "when another file registers the resources" do
    test "reports every resource on the use line and names the registering file" do
      issues = run_check(MissingAuthorizer, stub("AshCredoFixtures.Authorizers"))

      assert flagged(issues) == ~w(Open OpenWithInterface ViaFragment Generated)
      assert sorted_lines(issues) == List.duplicate(2, 4)

      assert issue_for(issues, "Open").message =~
               "registered in `#{@fixture_path}:" <>
                 "#{fixture_line("resource AshCredoFixtures.Authorizers.Open\n")}`"
    end
  end

  describe "excluded_resources" do
    test "skips a resource listed as a module" do
      issues =
        run_on_fixture_file(
          excluded_resources: [
            AshCredoFixtures.Authorizers.Open,
            AshCredoFixtures.Authorizers.Generated
          ]
        )

      assert flagged(issues) == ~w(OpenWithInterface ViaFragment)
    end

    test "matches a regex against the name as inspect prints it" do
      issues = run_on_fixture_file(excluded_resources: [~r/^AshCredoFixtures\.Authorizers\.Open/])

      assert flagged(issues) == ~w(ViaFragment Generated)
    end

    test "a non-matching entry skips nothing" do
      issues = run_on_fixture_file(excluded_resources: [~r/Elixir\./, "Open", :Open])

      assert flagged(issues) == ~w(Open OpenWithInterface ViaFragment Generated)
    end
  end

  describe "excluded_paths" do
    test "skips a domain file under test/ by default" do
      assert [] ==
               run_check(MissingAuthorizer, File.read!(@fixture_path),
                 __filename__: @fixture_path
               )
    end

    test "skips a domain file that matches a configured path" do
      assert [] ==
               run_check(MissingAuthorizer, stub("AshCredoFixtures.Authorizers"),
                 __filename__: "lib/my_app/authorizers.ex",
                 excluded_paths: ["lib/my_app"]
               )
    end
  end

  describe "silence" do
    test "no issue for a module that is not a domain" do
      assert [] = run_check(MissingAuthorizer, stub("AshCredoFixtures.Blog.Post"))
    end

    test "skips a domain nested under a module whose name is not a literal" do
      source = """
      defmodule unquote(name) do
        defmodule Authorizers do
          use Ash.Domain
        end
      end
      """

      assert [] = run_check(MissingAuthorizer, source)
    end

    test "ignores modules that do not use Ash.Domain" do
      source = """
      defmodule AshCredoFixtures.Authorizers do
        def hello, do: :world
      end
      """

      assert [] = run_check(MissingAuthorizer, source)
    end
  end

  test "emits a not-loadable config issue for an unknown domain" do
    assert [issue] = run_check(MissingAuthorizer, stub("Totally.Fake.Domain"))
    assert issue.line_no == 2
    assert issue.message =~ "Could not load"
    assert issue.message =~ "Totally.Fake.Domain"
    assert issue.message =~ "MissingAuthorizer"
  end
end
