defmodule AshCredo.Check.Design.MissingPrimaryActionTest do
  use AshCredo.CheckCase, clear_cache: true

  alias AshCredo.Check.Design.MissingPrimaryAction

  # Tests reference real fixture modules from `test/support/fixtures/ash_fixtures.ex`
  # so that compiled-introspection (`Ash.Resource.Info.actions/1`) returns the
  # fully-resolved action list:
  #
  #   * `AshCredoFixtures.Blog.Post` - has `read :read, primary?: true` plus
  #     multiple non-primary reads and multiple non-primary updates, and a
  #     primary `:create` via `defaults [:create, :update, :destroy]`.
  #   * `AshCredoFixtures.Blog.Tag` - has `create :create_basic` and
  #     `create :create_with_slug`, neither primary. Failure-path fixture.
  #   * `AshCredoFixtures.Accounts.User` - `defaults [:create, :read, :update, :destroy]`,
  #     single action of each type. Happy-path fixture.

  test "no issue for a resource with a single primary action per type" do
    source = """
    defmodule AshCredoFixtures.Accounts.User do
      use Ash.Resource, domain: AshCredoFixtures.Accounts
    end
    """

    assert [] = run_check(MissingPrimaryAction, source)
  end

  test "no issue when multiple reads exist but one is marked primary" do
    # Blog.Post has :read (primary), :published, :draft - three reads total
    # but :read is primary so no issue should fire for the read type.
    source = """
    defmodule AshCredoFixtures.Blog.Post do
      use Ash.Resource, domain: AshCredoFixtures.Blog
    end
    """

    assert [] = run_check(MissingPrimaryAction, source)
  end

  test "reports embedded resources too - Ash casts embeds via primary actions" do
    # EmbeddedAddress shadows the injected `:update` default without marking
    # it primary, leaving two non-primary updates. `Ash.EmbeddableType`
    # resolves updates via `primary_action!/2`, so this raises at runtime -
    # embedded resources are deliberately not exempt from this check, unlike
    # in the sibling Design checks (identities and code interfaces have no
    # effect on embedded resources; primary actions do).
    source = """
    defmodule AshCredoFixtures.Accounts.EmbeddedAddress do
      use Ash.Resource, data_layer: :embedded
    end
    """

    assert [issue] = run_check(MissingPrimaryAction, source)
    assert issue.trigger == "update"
  end

  test "reports an issue when multiple creates exist without primary" do
    # Blog.Tag has :create_basic and :create_with_slug, neither primary.
    source = """
    defmodule AshCredoFixtures.Blog.Tag do
      use Ash.Resource, domain: AshCredoFixtures.Blog
    end
    """

    assert [issue] = run_check(MissingPrimaryAction, source)
    assert issue.trigger == "create"
    assert issue.message =~ "Multiple `create` actions"
    assert issue.message =~ "primary?"
    # Without an `actions` block the issue anchors on the `use` line.
    assert issue.line_no == 2
  end

  test "anchors the issue on the `actions` block when the source has one" do
    source = """
    defmodule AshCredoFixtures.Blog.Tag do
      use Ash.Resource, domain: AshCredoFixtures.Blog

      actions do
        create :create_basic
      end
    end
    """

    assert [issue] = run_check(MissingPrimaryAction, source)
    assert issue.line_no == 4
  end

  test "no issue for multiple generic actions without a primary" do
    # Blog.GenericActions has `:ping` and `:pong` generic actions, neither
    # primary. Generic actions are never invoked implicitly so `primary?` has
    # no behavioral effect - the check must not flag them.
    source = """
    defmodule AshCredoFixtures.Blog.GenericActions do
      use Ash.Resource, domain: AshCredoFixtures.Blog
    end
    """

    assert [] = run_check(MissingPrimaryAction, source)
  end

  test "alias-expands a top-level aliased defmodule name to the real module" do
    # Regression: `Introspection.all_modules_with_path/1` used to treat the
    # literal segments of a `defmodule` name as absolute, so a top-level
    # `defmodule Tag` that depended on a preceding `alias ..., as: Tag`
    # would be classified as `Tag` (unloadable) instead of the real
    # `AshCredoFixtures.Blog.Tag` module. The check would then emit a
    # `:not_loadable` diagnostic instead of the actual lint result.
    source = """
    alias AshCredoFixtures.Blog.Tag

    defmodule Tag do
      use Ash.Resource, domain: AshCredoFixtures.Blog
    end
    """

    assert [issue] = run_check(MissingPrimaryAction, source)
    assert issue.trigger == "create"
    assert issue.message =~ "Multiple `create` actions"
  end

  test "ignores modules that are not Ash resources" do
    source = """
    defmodule MyApp.Utils do
      def hello, do: :world
    end
    """

    assert [] = run_check(MissingPrimaryAction, source)
  end

  test "emits a not-loadable config issue for an unknown resource" do
    source = """
    defmodule Totally.Fake.Resource do
      use Ash.Resource, domain: AshCredoFixtures.Blog
    end
    """

    assert [issue] = run_check(MissingPrimaryAction, source)
    assert issue.message =~ "Could not load"
    assert issue.message =~ "Totally.Fake.Resource"
  end

  test "deduplicates :not_loadable diagnostics across multiple references to the same module" do
    # Two source files (or two run_check invocations) referencing the same
    # unloadable module should produce only ONE diagnostic. Verifies the
    # `Orchestration.with_unique_not_loadable/2` dedup wired through
    # `:not_loadable` branches in every compile-dependent check.
    first_source = """
    defmodule Totally.Fake.Dedup do
      use Ash.Resource, domain: AshCredoFixtures.Blog
    end
    """

    second_source = """
    defmodule Totally.Fake.Dedup do
      use Ash.Resource, domain: AshCredoFixtures.Blog
    end
    """

    assert [issue] = run_check(MissingPrimaryAction, first_source)
    assert issue.message =~ "Could not load"
    assert issue.message =~ "Totally.Fake.Dedup"

    # Second invocation against the same broken module - already warned, so
    # the dedup helper returns [] without re-emitting.
    assert [] = run_check(MissingPrimaryAction, second_source)
  end
end
