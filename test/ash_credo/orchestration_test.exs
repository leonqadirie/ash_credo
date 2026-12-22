defmodule AshCredo.OrchestrationTest do
  use AshCredo.CheckCase, clear_cache: true

  alias AshCredo.Check.{Refactor, Warning}
  alias AshCredo.Orchestration

  describe "with_unique_not_loadable/2" do
    test "builds the issue the first time a module is seen and nothing after that" do
      build = fn -> :issue end

      assert Orchestration.with_unique_not_loadable(Some.Unloadable, build) == [:issue]
      assert Orchestration.with_unique_not_loadable(Some.Unloadable, build) == []
      assert Orchestration.with_unique_not_loadable(Another.Unloadable, build) == [:issue]
    end
  end

  describe "resource fragments" do
    # Every section holds a defect of its own, so each check that judges
    # entities one by one reports the same issues for the resource and for
    # the fragment.
    @entity_checks [
      Refactor.AnonymousFunctionInDsl,
      Warning.CompileTimeDefault,
      Warning.MissingBuiltinWrapper,
      Warning.OverlyPermissivePolicy,
      Warning.PinnedTimeInExpression,
      Warning.SensitiveAttributeExposed,
      Warning.SensitiveFieldInAccept,
      Warning.WildcardAcceptOnAction
    ]

    defp module_using(use) do
      """
      defmodule MyApp.Post.Part do
        use #{use}

        attributes do
          attribute :password, :string
          attribute :published_at, :utc_datetime, default: DateTime.utc_now()
        end

        actions do
          default_accept :*

          create :register do
            accept [:is_admin]
            set_attribute(:status, :draft)
            change fn changeset, _context -> changeset end
          end

          update :rename

          read :recent do
            filter expr(published_at > ^DateTime.utc_now())
          end
        end

        policies do
          policy always() do
            authorize_if always()
          end
        end
      end
      """
    end

    for check <- @entity_checks do
      test "#{inspect(check)} reports the same issues in a fragment as in a resource" do
        in_resource = run_check(unquote(check), module_using("Ash.Resource"))

        in_fragment =
          run_check(unquote(check), module_using("Spark.Dsl.Fragment, of: Ash.Resource"))

        in_domain = run_check(unquote(check), module_using("Spark.Dsl.Fragment, of: Ash.Domain"))

        assert [_] = in_resource

        assert Enum.map(in_fragment, &{&1.line_no, &1.message}) ==
                 Enum.map(in_resource, &{&1.line_no, &1.message})

        assert [] = in_domain
      end
    end
  end
end
