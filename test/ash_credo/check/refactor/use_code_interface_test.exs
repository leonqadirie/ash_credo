defmodule AshCredo.Check.Refactor.UseCodeInterfaceTest do
  use AshCredo.CheckCase, clear_cache: true

  alias AshCredo.Cache
  alias AshCredo.Check.Refactor.UseCodeInterface
  alias AshCredo.Introspection.Compiled, as: CompiledIntrospection

  # The synthetic source strings in these tests reference real fixture modules
  # loaded from `test/support/fixtures/ash_fixtures.ex`:
  #
  #   * `AshCredoFixtures.Blog`           - a domain
  #   * `AshCredoFixtures.Blog.Post`      - a resource in Blog
  #   * `AshCredoFixtures.Accounts`       - a second domain
  #   * `AshCredoFixtures.Accounts.User`  - a resource in Accounts
  #   * `AshCredoFixtures.Plain`          - a non-Ash module
  #
  # The check resolves each referenced name to an atom and then queries the
  # compiled-BEAM introspection, exercising the real classification path.

  # ── AST short-circuits (no introspection needed) ──────────────────────────

  describe "AST short-circuits" do
    test "no issue for non-Ash call" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list_published do
          SomeOtherLib.read(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      assert [] = run_check(UseCodeInterface, source)
    end

    test "no issue when resource is a variable" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list(resource) do
          Ash.read!(resource, action: :published)
        end
      end
      """

      assert [] = run_check(UseCodeInterface, source)
    end

    test "no issue when action is a variable" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list(action) do
          Ash.read!(AshCredoFixtures.Blog.Post, action: action)
        end
      end
      """

      assert [] = run_check(UseCodeInterface, source)
    end

    test "Ash.read without an :action key falls back to the primary :read action" do
      # `Ash.read!/2` without an `:action` keyword dispatches to the resource's
      # primary :read action. The check mirrors that, so bare-form callers get
      # the same list-interface suggestion as the explicit form.
      source = """
      defmodule AshCredoFixtures.Blog do
        def list_posts(actor) do
          Ash.read!(AshCredoFixtures.Blog.Post, actor: actor)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.read!"
      # Same-domain caller, :read has both a resource and a domain interface;
      # `:auto` prefers the resource interface (`all_posts`).
      assert issue.message =~ "AshCredoFixtures.Blog.Post.all_posts!"
    end

    test "bare Ash.read!(Resource) (no opts) also flags via the primary :read fallback" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list_posts do
          Ash.read!(AshCredoFixtures.Blog.Post)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.read!"
      assert issue.message =~ "AshCredoFixtures.Blog.Post.all_posts!"
    end

    test "bare Ash.get! uses a matching get-by code interface" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def get_post(id) do
          Ash.get!(AshCredoFixtures.Blog.Post, id)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.get!"
      assert issue.message =~ "`AshCredoFixtures.Blog.Post.get_post_by_id!(id)`"
      refute issue.message =~ "all_posts"
    end

    test "Ash.get! keeps its missing-record behavior in the suggested call" do
      for {opts, call} <- [
            {"not_found_error?: true", "get_post_by_id!(id)"},
            {"not_found_error?: false", "get_post_by_id!(id, not_found_error?: false)"},
            {"error?: false", "get_post_by_id!(id, not_found_error?: false)"},
            {"error?: false, not_found_error?: flag",
             "get_post_by_id!(id, not_found_error?: false)"}
          ] do
        source = """
        defmodule AshCredoFixtures.Blog do
          def get_post(id, flag), do: Ash.get!(AshCredoFixtures.Blog.Post, id, #{opts})
        end
        """

        assert [issue] = run_check(UseCodeInterface, source)
        assert issue.message =~ "`AshCredoFixtures.Blog.Post.#{call}`"
      end
    end

    test "Ash.get! is ignored when a missing-record option is dynamic" do
      for opts <- ["not_found_error?: flag", "error?: flag"] do
        source = """
        defmodule AshCredoFixtures.Blog do
          def get_post(id, flag), do: Ash.get!(AshCredoFixtures.Blog.Post, id, #{opts})
        end
        """

        assert [] = run_check(UseCodeInterface, source)
      end
    end

    test "calls with dynamic options are ignored" do
      for call <- [
            "Ash.get!(Post, id, opts)",
            "Post |> Ash.get(id, opts)",
            "Ash.read_one(Post, opts)",
            "Post |> Ash.read_one!(opts)"
          ] do
        source = """
        defmodule AshCredoFixtures.Blog do
          alias AshCredoFixtures.Blog.Post
          def run(id, opts), do: {id, #{call}}
        end
        """

        assert {call, []} == {call, run_check(UseCodeInterface, source)}
      end
    end

    test "a suggested get-by define keeps not_found_error?: false" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def get_user(id), do: Ash.get(AshCredoFixtures.Accounts.User, id, not_found_error?: false)
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)

      assert issue.message =~
               "`define :get_by_id, action: :read, get_by: [:id], not_found_error?: false`"
    end

    test "bare Ash.get! without a matching get-by interface suggests defining one" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def get_user(id) do
          Ash.get!(AshCredoFixtures.Accounts.User, id)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.get!"
      assert issue.message =~ "Prefer a get-by code interface"
      assert issue.message =~ "AshCredoFixtures.Accounts.User"
      assert issue.message =~ "`define :get_by_id, action: :read, get_by: [:id]`"
      refute issue.message =~ "define :read"
    end

    test "bare Ash.stream! uses a list interface with stream enabled" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def stream_posts do
          Ash.stream!(AshCredoFixtures.Blog.Post)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.stream!"
      assert issue.message =~ "AshCredoFixtures.Blog.Post.all_posts!(stream?: true)"
    end

    test "Ash.read_one uses only a no-key get interface" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def one_account do
          Ash.read_one!(AshCredoFixtures.Accounts.Account, action: :read)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.read_one!"
      assert issue.message =~ "AshCredoFixtures.Accounts.Account.single_account!()"
      refute issue.message =~ "get_account_by_email"
    end

    test "Ash.read_one treats action-level get? as an effective get interface" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def one_account do
          Ash.read_one!(AshCredoFixtures.Accounts.Account, action: :singleton)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.read_one!"

      assert issue.message =~
               "AshCredoFixtures.Accounts.Account.action_single_account!(not_found_error?: false)"
    end

    test "Ash.read_one preserves an explicit not_found_error? override" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def one_account do
          Ash.read_one!(
            AshCredoFixtures.Accounts.Account,
            action: :read,
            not_found_error?: true
          )
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "single_account!(not_found_error?: true)"
    end

    test "Ash.read_one is ignored when not_found_error? is dynamic" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def one_account(not_found_error?) do
          Ash.read_one!(
            AshCredoFixtures.Accounts.Account,
            action: :read,
            not_found_error?: not_found_error?
          )
        end
      end
      """

      assert [] = run_check(UseCodeInterface, source)
    end

    test "Ash.read_one does not suggest a list or keyed interface" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def one_post do
          Ash.read_one!(AshCredoFixtures.Blog.Post, action: :read)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "`define :read, get?: true, not_found_error?: false`"
      refute issue.message =~ "all_posts"
      refute issue.message =~ "get_post_by_id"
    end

    test "Ash.read_first is ignored because code interfaces cannot preserve its semantics" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def first_account do
          Ash.read_first!(AshCredoFixtures.Accounts.Account, action: :read)
        end
      end
      """

      assert [] = run_check(UseCodeInterface, source)
    end

    test "Ash.get/2 can match an identity whose key is :action" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def find(action) do
          Ash.get!(AshCredoFixtures.Accounts.Account, action: action)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.get!"

      assert issue.message =~
               "AshCredoFixtures.Accounts.Account.get_account_by_action!(action)"
    end

    test "bare Ash.read!(Unloadable) still emits the :not_loadable diagnostic" do
      source = """
      defmodule SomeController do
        def list do
          Ash.read!(Totally.Fake.NoOpts)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "Could not load"
      assert issue.message =~ "Totally.Fake.NoOpts"
    end
  end

  # ── Unknown modules and non-resources ──────────────────────────────────────

  describe "unknown modules" do
    test "not-loadable resource emits a config error issue" do
      source = """
      defmodule SomeController do
        def list do
          Ash.read!(Totally.Fake.Module, action: :published)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "Could not load"
      assert issue.message =~ "Totally.Fake.Module"
      assert issue.message =~ "mix compile"
    end

    test "plain Elixir module is silently skipped" do
      source = """
      defmodule SomeController do
        def list do
          Ash.read!(AshCredoFixtures.Plain, action: :anything)
        end
      end
      """

      assert [] = run_check(UseCodeInterface, source)
    end
  end

  # ── Same-domain: suggest the resource-level code interface ─────────────────

  describe "same-domain, resource interface exists" do
    test "suggests the exact function when interface name differs from action" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list_published do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.read!"
      assert issue.message =~ "AshCredoFixtures.Blog.Post.published_posts!"
      assert issue.message =~ "Ash.read!"
    end

    test "suggests the non-bang function for non-bang calls" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list_published do
          Ash.read(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "AshCredoFixtures.Blog.Post.published_posts"
      refute issue.message =~ "published_posts!"
    end

    test "caller is a sibling resource in the same domain" do
      source = """
      defmodule AshCredoFixtures.Accounts.User do
        def list_published do
          Ash.read!(AshCredoFixtures.Accounts.User, action: :read)
        end
      end
      """

      # Accounts.User has no interfaces at all, but AshCredoFixtures.Accounts
      # also has no domain-level interface for :read - so we fall through to
      # "define a resource-level interface".
      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "Prefer a code interface on"
      assert issue.message =~ "AshCredoFixtures.Accounts.User"
      assert issue.message =~ "define :read"
    end

    test "aliased top-level defmodule caller is classified via its real module" do
      # Regression: `AshApi.push_module_stack` previously stored raw literal
      # segments of the `defmodule` name. A top-level `defmodule User` that
      # relied on a preceding `alias ..., as: User` was classified as the
      # bare `User`, which failed domain lookup and fell through to the
      # wrong branch. With alias expansion it must resolve to the real
      # `AshCredoFixtures.Accounts.User` and emit the same-domain suggestion.
      source = """
      alias AshCredoFixtures.Accounts.User

      defmodule User do
        def list_published do
          Ash.read!(AshCredoFixtures.Accounts.User, action: :read)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "Prefer a code interface on"
      assert issue.message =~ "AshCredoFixtures.Accounts.User"
      assert issue.message =~ "define :read"
    end
  end

  # ── Same-domain: resource interface missing, domain interface exists ───────

  describe "same-domain, only domain interface exists" do
    test "suggests the domain function when resource has no matching interface" do
      # `:publish` has a domain interface (:publish_post) but no resource
      # interface, so the same-domain caller falls through to the domain.
      source = """
      defmodule AshCredoFixtures.Blog do
        def publish_it do
          Ash.Changeset.for_update(%AshCredoFixtures.Blog.Post{}, :publish, %{})
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)

      assert issue.message ==
               "Prefer `AshCredoFixtures.Blog.changeset_to_publish_post` over `Ash.Changeset.for_update/3`."
    end
  end

  # ── Same-domain: action exists, no interface anywhere ──────────────────────

  describe "same-domain, no interface anywhere" do
    test "suggests defining a resource-level code interface" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def drafts do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :draft)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "Prefer a code interface on"
      assert issue.message =~ "AshCredoFixtures.Blog.Post"
      assert issue.message =~ "define :draft"
    end
  end

  # ── Cross-domain: suggest the domain-level code interface ──────────────────

  describe "cross-domain, domain interface exists" do
    test "caller in a different domain is pointed at the resource's domain interface" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def publish_it do
          Ash.Changeset.for_update(%AshCredoFixtures.Blog.Post{}, :publish, %{})
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "AshCredoFixtures.Blog.changeset_to_publish_post"
      assert issue.message =~ "Ash.Changeset.for_update"
    end

    test "caller is a plain module (no domain) with resource domain interface" do
      source = """
      defmodule SomeController do
        def publish_it do
          Ash.Changeset.for_update(%AshCredoFixtures.Blog.Post{}, :publish, %{})
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "AshCredoFixtures.Blog.changeset_to_publish_post"
    end
  end

  describe "callers outside any module" do
    test "a top-level call is classified as outside the resource's domain" do
      source = """
      Ash.read!(AshCredoFixtures.Blog.Post, action: :draft)
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "Prefer a code interface on `AshCredoFixtures.Blog`"
      assert issue.message =~ "define :some_name, action: :draft"
    end
  end

  describe "cross-domain, only resource interface exists" do
    test "falls back to the resource interface when the domain has none for the action" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def get_published do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      # :published has a resource interface (published_posts) but no domain
      # interface. Cross-domain → prefer domain, but fall through to resource.
      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "AshCredoFixtures.Blog.Post.published_posts!"
    end
  end

  describe "cross-domain, no interface anywhere" do
    test "suggests defining a domain-level interface" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def drafts do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :draft)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "Prefer a code interface on"
      assert issue.message =~ "AshCredoFixtures.Blog"
      assert issue.message =~ "define :some_name, action: :draft"
    end
  end

  describe "domain with a calculation interface" do
    test "skips the calculation interface and suggests the domain action interface" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def figures do
          Ash.read!(AshCredoFixtures.Blog.Figure)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "AshCredoFixtures.Blog.list_figures!"
    end

    test "suggests defining an interface for an uncovered action in a domain with calculation interfaces" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def drafts do
          Ash.read!(AshCredoFixtures.Blog.Figure, action: :draft)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "define :some_name, action: :draft"
    end
  end

  # ── Builder calls ──────────────────────────────────────────────────────────

  describe "builder calls" do
    test "Ash.Query.for_read suggests the query_to_* helper" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def published_query do
          Ash.Query.for_read(AshCredoFixtures.Blog.Post, :published)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.Query.for_read"
      assert issue.message =~ "query_to_published_posts"
    end

    test "Ash.Changeset.for_create with no matching interface suggests defining one" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def create_post(params) do
          Ash.Changeset.for_create(AshCredoFixtures.Blog.Post, :create, params)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.Changeset.for_create"
      assert issue.message =~ "Prefer a code interface"
      assert issue.message =~ "define :create"
    end

    test "aliased Ash.Query.for_read still resolves" do
      source = """
      defmodule AshCredoFixtures.Blog do
        alias Ash.Query

        def published_query do
          Query.for_read(AshCredoFixtures.Blog.Post, :published)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.Query.for_read"
      assert issue.message =~ "query_to_published_posts"
    end
  end

  describe "excluded_paths" do
    test "skips files under test directories by default" do
      source = """
      defmodule MyApp.Factory do
        def post do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      assert [] =
               run_check(UseCodeInterface, source, __filename__: "test/support/factory.ex")
    end

    test "an excluded file emits no Ash-missing diagnostic either" do
      # The path filter lives in active?/2, which the compiled-check guard
      # consults before the Ash-availability check - so excluded files
      # stay fully silent even when Ash is not loadable.
      Cache.put({CompiledIntrospection, :ash_available?}, false)

      source = """
      defmodule MyApp.Factory do
        def post do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      assert [] =
               run_check(UseCodeInterface, source, __filename__: "test/support/factory.ex")
    end

    test "can be overridden to also scan test files" do
      source = """
      defmodule MyApp.Factory do
        def post do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      assert [issue] =
               run_check(UseCodeInterface, source,
                 __filename__: "test/support/factory.ex",
                 excluded_paths: []
               )

      assert issue.message =~ "published_posts"
    end
  end

  # ── Long-tail suggestion families ──────────────────────────────────────────
  #
  # These exercise the message variants that only appear with specific
  # interface configurations on `AshCredoFixtures.Accounts.Account`,
  # `AshCredoFixtures.Blog.Article`, and `AshCredoFixtures.Standalone`.

  describe "suggestion long tail" do
    test "Ash.get! with a map lookup matches a get_by_identity interface via its identity keys" do
      source = """
      defmodule MyApp.Signups do
        def find(email) do
          Ash.get!(AshCredoFixtures.Accounts.Account, %{email: email})
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.get!"
      assert issue.line_no == 3

      assert issue.message =~
               "AshCredoFixtures.Accounts.Account.get_account_by_email!(email)"

      refute issue.message =~ "fetch_account_by_id"
    end

    test "an interface with not_found_error?: false gets the option its caller relies on" do
      source = """
      defmodule MyApp.Signups do
        def find(id) do
          Ash.get(AshCredoFixtures.Accounts.Account, id)
          Ash.get(AshCredoFixtures.Accounts.Account, id, not_found_error?: false)
        end
      end
      """

      assert [errors, returns_nil] = run_check(UseCodeInterface, source)
      assert errors.trigger == "Ash.get"
      assert errors.line_no == 3
      assert errors.message =~ "fetch_account_by_id(id, not_found_error?: true)"
      assert returns_nil.message =~ "AshCredoFixtures.Accounts.Account.fetch_account_by_id(id)"
    end

    test "Ash.ActionInput.for_action suggests the input_to_* helper" do
      source = """
      defmodule MyApp.Signups do
        def activation_input do
          Ash.ActionInput.for_action(AshCredoFixtures.Accounts.Account, :activate)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.ActionInput.for_action"
      assert issue.line_no == 3
      assert issue.message =~ "AshCredoFixtures.Accounts.Account.input_to_activate"
    end

    test "outside-domain Ash.get! without any interface suggests a get-by define on the domain" do
      source = """
      defmodule MyApp.Web.ArticleController do
        def show(id) do
          Ash.get!(AshCredoFixtures.Blog.Article, id)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.get!"
      assert issue.line_no == 3
      assert issue.message =~ "Prefer a get-by code interface on `AshCredoFixtures.Blog`"
      assert issue.message =~ "define :get_by_id, action: :read, get_by: [:id]"

      assert issue.message =~
               "`resource AshCredoFixtures.Blog.Article do ... end` block of the domain"
    end

    test "outside-domain Ash.read_one! without any interface suggests a get define on the domain" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def one_draft do
          Ash.read_one!(AshCredoFixtures.Blog.Post, action: :draft)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "Prefer a get code interface on `AshCredoFixtures.Blog`"

      assert issue.message =~
               "`define :some_name, action: :draft, get?: true, not_found_error?: false`"
    end

    test "Ash.get! is ignored when the lookup keys are unknown" do
      # A variable id on a composite primary key gives no literal keys to
      # build a get-by suggestion from.
      source = """
      defmodule AshCredoFixtures.Accounts do
        def get_key(id) do
          Ash.get!(AshCredoFixtures.Accounts.TenantEmailKey, id)
        end
      end
      """

      assert [] = run_check(UseCodeInterface, source)
    end

    test "a domainless resource falls back to a resource-level define under :auto" do
      source = """
      defmodule MyApp.Web.StandaloneController do
        def list do
          Ash.read!(AshCredoFixtures.Standalone)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.read!"
      assert issue.line_no == 3
      assert issue.message =~ "Prefer a code interface on `AshCredoFixtures.Standalone`"
      assert issue.message =~ "define :read"
      assert issue.message =~ "inside the resource's `code_interface` block"
    end

    test "a domainless resource falls back to a resource-level define even under :domain scope" do
      source = """
      defmodule MyApp.Web.StandaloneController do
        def list do
          Ash.read!(AshCredoFixtures.Standalone)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source, prefer_interface_scope: :domain)
      assert issue.message =~ "Prefer a code interface on `AshCredoFixtures.Standalone`"
      assert issue.message =~ "inside the resource's `code_interface` block"
      refute issue.message =~ "domain"
    end

    test "a domainless resource's existing interface is suggested even under :domain scope" do
      source = """
      defmodule MyApp.Web.StandaloneController do
        def recent do
          Ash.read!(AshCredoFixtures.Standalone, action: :recent)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source, prefer_interface_scope: :domain)

      assert issue.message ==
               "Prefer `AshCredoFixtures.Standalone.recent_standalones!` over `Ash.read!/2`."
    end

    test "Ash.get! with an empty lookup map is ignored" do
      # `%{}` names no lookup keys, so there is no get-by interface to define.
      source = """
      defmodule AshCredoFixtures.Accounts do
        def get_user do
          Ash.get!(AshCredoFixtures.Accounts.User, %{})
        end
      end
      """

      assert [] = run_check(UseCodeInterface, source)
    end

    test "Ash.read! is not pointed at a get interface for the same action" do
      # Every `:read` interface on Account is a get interface, and none of
      # them can replace a call that lists records.
      source = """
      defmodule AshCredoFixtures.Accounts do
        def accounts do
          Ash.read!(AshCredoFixtures.Accounts.Account)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)

      assert issue.message ==
               "Prefer a code interface on `AshCredoFixtures.Accounts.Account` over `Ash.read!/1`. " <>
                 "Define one with `define :read` inside the resource's `code_interface` block."
    end

    test "Ash.Query.for_read is not pointed at a get interface for the same action" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def accounts_query do
          Ash.Query.for_read(AshCredoFixtures.Accounts.Account, :read)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)

      assert issue.message ==
               "Prefer a code interface on `AshCredoFixtures.Accounts.Account` over `Ash.Query.for_read/2`. " <>
                 "Define one with `define :read` inside the resource's `code_interface` block."
    end
  end

  # ── Implicit submodule alias ───────────────────────────────────────────────

  describe "defmodule-created aliases" do
    test "a nested defmodule aliases its name for the rest of the enclosing body" do
      # After `defmodule Post do ... end` inside `AshCredoFixtures.Blog`,
      # `Post` refers to `AshCredoFixtures.Blog.Post` - resolution goes to
      # the compiled fixture of that name.
      source = """
      defmodule AshCredoFixtures.Blog do
        defmodule Post do
        end

        def list_published do
          Ash.read!(Post, action: :published)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "AshCredoFixtures.Blog.Post.published_posts!"
    end

    test "a bare name without a nested defmodule is the top-level module" do
      # Elixir does NOT alias `Post` merely because the code sits inside
      # `defmodule AshCredoFixtures.Blog` - the ref is the top-level `Post`,
      # which is not loadable here, so the config diagnostic fires instead
      # of a suggestion borrowed from `AshCredoFixtures.Blog.Post`.
      source = """
      defmodule AshCredoFixtures.Blog do
        def list_published do
          Ash.read!(Post, action: :published)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "Could not load `Post`"
    end

    test "before the nested defmodule the bare name is still top-level" do
      # The defmodule-created alias only exists after the definition.
      source = """
      defmodule AshCredoFixtures.Blog do
        def list_published do
          Ash.read!(Post, action: :published)
        end

        defmodule Post do
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "Could not load `Post`"
    end

    test "a fully qualified ref resolves directly regardless of nesting" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def list_published do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "AshCredoFixtures.Blog.Post.published_posts!"
    end
  end

  # ── __MODULE__ in the resource position ───────────────────────────────────

  describe "__MODULE__" do
    test "bare __MODULE__ resolves to the enclosing resource" do
      source = """
      defmodule AshCredoFixtures.Blog.Post do
        def echo do
          Ash.read!(__MODULE__, action: :published)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "AshCredoFixtures.Blog.Post.published_posts!"
    end
  end

  # ── Struct literal + traced-record bindings for builders ───────────────────

  describe "struct literal as builder resource" do
    test "Ash.Changeset.for_update with a struct literal" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run(id) do
          Ash.Changeset.for_update(%AshCredoFixtures.Blog.Post{id: id}, :archive, %{})
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.Changeset.for_update"
      assert issue.message =~ "changeset_to_archive"
    end

    test "Ash.Changeset.for_destroy with a struct literal" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run do
          Ash.Changeset.for_destroy(%AshCredoFixtures.Blog.Post{}, :destroy, %{})
        end
      end
      """

      # `:destroy` is a default action on Post but has no code interface →
      # same-domain fallback is "define a resource interface".
      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.Changeset.for_destroy"
      assert issue.message =~ "define :destroy"
    end
  end

  describe "traced record bindings" do
    test "for_update sees records bound via Ash.get!" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run(id) do
          post = Ash.get!(AshCredoFixtures.Blog.Post, id)
          Ash.Changeset.for_update(post, :archive, %{})
        end
      end
      """

      issues = run_check(UseCodeInterface, source)
      update_issue = find_by_trigger(issues, "Ash.Changeset.for_update")
      assert update_issue
      assert update_issue.message =~ "changeset_to_archive"
    end

    test "for_update sees records piped through Ash.get!" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run(id) do
          AshCredoFixtures.Blog.Post
          |> Ash.get!(id)
          |> Ash.Changeset.for_update(:archive, %{})
        end
      end
      """

      issues = run_check(UseCodeInterface, source)
      update_issue = find_by_trigger(issues, "Ash.Changeset.for_update")
      assert update_issue
      assert update_issue.message =~ "changeset_to_archive"
    end

    test "for_destroy sees records bound via Ash.get!" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run(id) do
          post = Ash.get!(AshCredoFixtures.Blog.Post, id)
          Ash.Changeset.for_destroy(post, :destroy, %{})
        end
      end
      """

      issues = run_check(UseCodeInterface, source)
      assert find_by_trigger(issues, "Ash.Changeset.for_destroy")
    end

    test "non-bang Ash.get is not traced (it returns a result tuple, not a record)" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run(id) do
          post = Ash.get(AshCredoFixtures.Blog.Post, id)
          Ash.Changeset.for_update(post, :archive, %{})
        end
      end
      """

      issues = run_check(UseCodeInterface, source)
      refute find_by_trigger(issues, "Ash.Changeset.for_update")
    end

    test "no issue when a pattern binds the record again" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run(id) do
          post = Ash.get!(AshCredoFixtures.Blog.Post, id)
          {:ok, post} = first_comment(post)
          Ash.Changeset.for_update(post, :archive, %{})
        end
      end
      """

      issues = run_check(UseCodeInterface, source)
      refute find_by_trigger(issues, "Ash.Changeset.for_update")
    end

    test "for_update sees a copied record whose source is bound again" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run(id, figure_id) do
          post = Ash.get!(AshCredoFixtures.Blog.Post, id)
          other = post
          post = Ash.get!(AshCredoFixtures.Blog.Figure, figure_id)
          Ash.Changeset.for_update(other, :archive, %{})
        end
      end
      """

      issues = run_check(UseCodeInterface, source)
      update_issue = find_by_trigger(issues, "Ash.Changeset.for_update")
      assert update_issue
      assert update_issue.message =~ "changeset_to_archive"
    end

    test "no issue when the record origin is an unrelated helper" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run(id) do
          post = SomeRepo.load(id)
          Ash.Changeset.for_update(post, :archive, %{})
        end
      end
      """

      assert [] = run_check(UseCodeInterface, source)
    end

    test "for_create is not record-traced (would be a user error anyway)" do
      # `Ash.Changeset.for_create` expects a resource module, not a record.
      # The check must not trace `post` back to a resource for `for_create`.
      source = """
      defmodule AshCredoFixtures.Blog do
        def run(id) do
          post = Ash.get!(AshCredoFixtures.Blog.Post, id)
          Ash.Changeset.for_create(post, :create, %{})
        end
      end
      """

      # The for_create call is not flagged (post is not a literal module).
      # The Ash.get! call is also not flagged (action key is a positional arg).
      issues = run_check(UseCodeInterface, source)
      refute find_by_trigger(issues, "Ash.Changeset.for_create")
    end
  end

  # ── Bulk operations ────────────────────────────────────────────────────────

  describe "bulk operations" do
    test "Ash.bulk_create classifies arg 1 and arg 2 and explains bulk dispatch" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def import(inputs) do
          Ash.bulk_create(inputs, AshCredoFixtures.Blog.Post, :create)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.bulk_create"
      # `:create` has no resource-level interface on Post → "define :create"
      # path with the bulk-aware tail appended.
      assert issue.message =~ "define :create"

      assert issue.message =~
               "Code interfaces dispatch to `Ash.bulk_create` when called with a list"

      assert issue.message =~ "bulk_options: [...]"
      assert issue.message =~ "return_records?"
    end

    test "Ash.bulk_update traces query variable back to a literal resource" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def archive_all do
          query = Ash.Query.for_read(AshCredoFixtures.Blog.Post, :published)
          Ash.bulk_update(query, :archive, %{})
        end
      end
      """

      issues = run_check(UseCodeInterface, source)
      issue = find_by_trigger(issues, "Ash.bulk_update")
      assert issue
      # `:archive` has a resource-level interface on Post → "use" path with
      # the bulk-aware tail appended.
      assert issue.message =~ "AshCredoFixtures.Blog.Post.archive`"

      assert issue.message =~
               "Code interfaces dispatch to `Ash.bulk_update` when called with a query or list"

      assert issue.message =~ "bulk_options: [...]"
    end

    test "Ash.bulk_destroy! with piped query traces through the pipe" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def cleanup do
          AshCredoFixtures.Blog.Post
          |> Ash.Query.for_read(:published)
          |> Ash.bulk_destroy!(:destroy, %{})
        end
      end
      """

      issues = run_check(UseCodeInterface, source)
      issue = find_by_trigger(issues, "Ash.bulk_destroy!")
      assert issue

      assert issue.message =~
               "Code interfaces dispatch to `Ash.bulk_destroy` when called with a query or list"

      assert issue.message =~ "bulk_options: [...]"
      # Destroy code interfaces honor top-level `return_destroyed?:` and
      # overwrite any `return_records?:` passed under `bulk_options:` (see
      # `Ash.CodeInterface.destroy_act/9`). The destroy tail must steer
      # users at `return_destroyed?:` and avoid suggesting `return_records?`.
      assert issue.message =~ "use `return_destroyed?: true` to return destroyed records"
      refute issue.message =~ "return_records?"
    end

    test "a bare resource subject is replaced by a query" do
      # The generated function reads a module as a primary key.
      source = """
      defmodule AshCredoFixtures.Blog do
        def run do
          Ash.bulk_update(AshCredoFixtures.Blog.Post, :archive, %{})
          AshCredoFixtures.Blog.Post |> Ash.bulk_destroy!(:destroy, %{})
        end
      end
      """

      issues = run_check(UseCodeInterface, source)
      assert [update, destroy] = Enum.sort_by(issues, & &1.line_no)
      assert update.message =~ "Prefer `AshCredoFixtures.Blog.Post.archive`"
      assert update.message =~ "Pass `Ash.Query.new(AshCredoFixtures.Blog.Post)` as the subject"
      assert destroy.message =~ "Pass `Ash.Query.new(AshCredoFixtures.Blog.Post)` as the subject"
    end

    test "a stream, or a subject that may be one, gets no advice" do
      # The generated function reads a stream as a primary key.
      for {call, advised?} <- [
            {"Ash.bulk_update(Ash.stream!(Post), :archive, %{}, resource: Post)", false},
            {"Post |> Ash.stream!() |> Ash.bulk_update(:archive, %{}, resource: Post)", false},
            {"stream = Ash.stream!(Post); Ash.bulk_destroy(stream, :destroy, %{})", false},
            {"Ash.bulk_update(posts, :archive, %{}, resource: Post)", false},
            {"query = Ash.Query.new(Post); Ash.bulk_update(query, :archive, %{}, resource: Post)",
             true}
          ] do
        source = """
        defmodule AshCredoFixtures.Blog do
          alias AshCredoFixtures.Blog.Post
          def run(posts), do: (#{call}; posts)
        end
        """

        advised =
          for %{trigger: "Ash.bulk_" <> _} <- run_check(UseCodeInterface, source), do: true

        assert {call, advised} == {call, if(advised?, do: [true], else: [])}
      end
    end
  end

  test "writes and traced queries with an action option get no interface advice" do
    # An interface call could drop the query's filters or a changeset.
    source = """
    defmodule AshCredoFixtures.Blog do
      alias AshCredoFixtures.Blog.Post

      def run(params) do
        Ash.create!(Post, params, action: :publish)
        Ash.update!(%Post{}, action: :archive)
        Ash.read!(Ash.Query.new(Post), action: :published)
        Ash.create!(Totally.Fake.Resource, params, action: :publish)
      end
    end
    """

    assert [] = run_check(UseCodeInterface, source)
  end

  test "Ash.Changeset.for_action gets advice for each write action type" do
    for {subject, action} <- [{"Post", :create}, {"%Post{}", :archive}, {"%Post{}", :destroy}] do
      source = """
      defmodule AshCredoFixtures.Blog do
        alias AshCredoFixtures.Blog.Post
        def run, do: Ash.Changeset.for_action(#{subject}, #{inspect(action)})
      end
      """

      assert [%{trigger: "Ash.Changeset.for_action"}] = run_check(UseCodeInterface, source)
    end
  end

  describe "actions of a type the call cannot run" do
    test "get no interface advice, because the interface would behave differently" do
      for call <- [
            "Ash.read!(Post, action: :archive)",
            "Ash.get!(Post, 1, action: :archive)",
            "Ash.stream!(Post, action: :create)",
            "Ash.Query.for_read(Post, :archive)",
            "Ash.Changeset.for_create(Post, :read)",
            "Ash.Changeset.for_update(%Post{}, :destroy)",
            "Ash.Changeset.for_destroy(%Post{}, :archive)",
            "Ash.Changeset.for_action(Post, :read)",
            "Ash.ActionInput.for_action(Post, :create)",
            "Ash.bulk_create([], Post, :archive)",
            "Ash.bulk_update(Post, :destroy, %{})",
            "Ash.bulk_destroy(Post, :archive, %{})"
          ] do
        source = """
        defmodule AshCredoFixtures.Blog do
          alias AshCredoFixtures.Blog.Post
          def run, do: #{call}
        end
        """

        assert {call, run_check(UseCodeInterface, source)} == {call, []}
      end
    end
  end

  # ── Configuration: enforce_code_interface_in_domain ────────────────────────

  describe "enforce_code_interface_in_domain" do
    test "false silences in-domain callers but still flags callers outside the domain" do
      in_domain = """
      defmodule AshCredoFixtures.Blog do
        def list_published do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      outside_domain = """
      defmodule AshCredoFixtures.Accounts do
        def list_published do
          Ash.Changeset.for_update(%AshCredoFixtures.Blog.Post{}, :publish, %{})
        end
      end
      """

      assert [] =
               run_check(UseCodeInterface, in_domain, enforce_code_interface_in_domain: false)

      assert [_issue] =
               run_check(UseCodeInterface, outside_domain,
                 enforce_code_interface_in_domain: false
               )
    end

    test "false silently ignores in-domain unknown-action calls (owned by UnknownAction)" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :publishd)
        end
      end
      """

      # `UseCodeInterface` no longer emits unknown-action issues; the
      # `Warning.UnknownAction` check owns that diagnostic. With the
      # in-domain enforcement off, this call site is silent here.
      assert [] =
               run_check(UseCodeInterface, source, enforce_code_interface_in_domain: false)
    end

    test "false does not suppress the :not_loadable config error" do
      # :not_loadable is gated by outside_domain, not in_domain.
      source = """
      defmodule AshCredoFixtures.Blog do
        def list do
          Ash.read!(Totally.Fake.Module, action: :x)
        end
      end
      """

      assert [issue] =
               run_check(UseCodeInterface, source, enforce_code_interface_in_domain: false)

      assert issue.message =~ "Could not load"
    end

    test "default true flags a change module in the resource's domain namespace" do
      # `AshCredoFixtures.Blog.Changes.Archive` is a fixture `Ash.Resource.Change`
      # module. Its namespace sits under `AshCredoFixtures.Blog`, which is a
      # loaded `Ash.Domain`, so the check classifies it as in-domain and
      # flags the call under default settings.
      source = """
      defmodule AshCredoFixtures.Blog.Changes.Archive do
        use Ash.Resource.Change

        def change(changeset, _opts, _context) do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
          changeset
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.read!"
      assert issue.message =~ "AshCredoFixtures.Blog.Post.published_posts!"
    end

    test "false exempts a change module calling a resource in its own domain" do
      source = """
      defmodule AshCredoFixtures.Blog.Changes.Archive do
        use Ash.Resource.Change

        def change(changeset, _opts, _context) do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
          changeset
        end
      end
      """

      assert [] =
               run_check(UseCodeInterface, source, enforce_code_interface_in_domain: false)
    end

    test "false still flags a change module calling a cross-domain resource" do
      # The change module is in AshCredoFixtures.Blog's namespace but it's
      # calling AshCredoFixtures.Accounts.User, which belongs to a different
      # domain. Opinion A wants cross-domain calls caught even from change
      # modules - verify the in_domain=false setting doesn't silence this.
      source = """
      defmodule AshCredoFixtures.Blog.Changes.Archive do
        use Ash.Resource.Change

        def change(changeset, _opts, _context) do
          Ash.read!(AshCredoFixtures.Accounts.User, action: :read)
          changeset
        end
      end
      """

      assert [_issue] =
               run_check(UseCodeInterface, source, enforce_code_interface_in_domain: false)
    end

    test "default true flags an inline `change fn` inside a resource DSL" do
      # Inline changes (defined via an anonymous function directly in the
      # resource's `actions` block) are lexically inside the resource's
      # `defmodule`, so the innermost enclosing module IS the resource
      # itself. `caller_domain/1` resolves it through the "caller is an
      # Ash.Resource" branch without needing the callback-module heuristic.
      source = """
      defmodule AshCredoFixtures.Blog.Post do
        use Ash.Resource,
          domain: AshCredoFixtures.Blog,
          validate_domain_inclusion?: false

        actions do
          update :archive do
            change fn changeset, _context ->
              Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
              changeset
            end
          end
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.trigger == "Ash.read!"
      assert issue.message =~ "AshCredoFixtures.Blog.Post.published_posts!"
    end

    test "false exempts an inline `change fn` calling a resource in the same domain" do
      source = """
      defmodule AshCredoFixtures.Blog.Post do
        use Ash.Resource,
          domain: AshCredoFixtures.Blog,
          validate_domain_inclusion?: false

        actions do
          update :archive do
            change fn changeset, _context ->
              Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
              changeset
            end
          end
        end
      end
      """

      assert [] =
               run_check(UseCodeInterface, source, enforce_code_interface_in_domain: false)
    end

    test "false still flags an inline `change fn` calling a cross-domain resource" do
      source = """
      defmodule AshCredoFixtures.Blog.Post do
        use Ash.Resource,
          domain: AshCredoFixtures.Blog,
          validate_domain_inclusion?: false

        actions do
          update :archive do
            change fn changeset, _context ->
              Ash.read!(AshCredoFixtures.Accounts.User, action: :read)
              changeset
            end
          end
        end
      end
      """

      assert [_issue] =
               run_check(UseCodeInterface, source, enforce_code_interface_in_domain: false)
    end
  end

  # ── Configuration: enforce_code_interface_outside_domain ──────────────────

  describe "enforce_code_interface_outside_domain" do
    test "false silences a caller in a different known domain" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def list_published do
          Ash.Changeset.for_update(%AshCredoFixtures.Blog.Post{}, :publish, %{})
        end
      end
      """

      assert [] =
               run_check(UseCodeInterface, source, enforce_code_interface_outside_domain: false)
    end

    test "false silences plain (no-domain) callers" do
      source = """
      defmodule SomeController do
        def list do
          Ash.Changeset.for_update(%AshCredoFixtures.Blog.Post{}, :publish, %{})
        end
      end
      """

      assert [] =
               run_check(UseCodeInterface, source, enforce_code_interface_outside_domain: false)
    end

    test "false silences :not_loadable config errors" do
      source = """
      defmodule SomeController do
        def list do
          Ash.read!(Totally.Fake.Module, action: :x)
        end
      end
      """

      assert [] =
               run_check(UseCodeInterface, source, enforce_code_interface_outside_domain: false)
    end

    test "false still flags in-domain callers" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      assert [_issue] =
               run_check(UseCodeInterface, source, enforce_code_interface_outside_domain: false)
    end

    test "false silently ignores outside-domain unknown-action calls (owned by UnknownAction)" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :publishd)
        end
      end
      """

      # `UseCodeInterface` no longer emits unknown-action issues; the
      # `Warning.UnknownAction` check owns that diagnostic. With the
      # outside-domain enforcement off, this call site is silent here.
      assert [] =
               run_check(UseCodeInterface, source, enforce_code_interface_outside_domain: false)
    end
  end

  # ── Configuration: prefer_interface_scope ──────────────────────────────────

  describe "prefer_interface_scope" do
    test ":auto (default) suggests the resource interface for in-domain callers on :read" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :read)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "AshCredoFixtures.Blog.Post.all_posts!"
    end

    test ":auto suggests the domain interface for outside-domain callers on :read" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :read)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source)
      assert issue.message =~ "AshCredoFixtures.Blog.list_posts!"
    end

    test ":resource overrides auto for outside-domain callers on :read" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :read)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source, prefer_interface_scope: :resource)
      assert issue.message =~ "AshCredoFixtures.Blog.Post.all_posts!"
    end

    test ":domain overrides auto for in-domain callers on :read" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :read)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source, prefer_interface_scope: :domain)
      assert issue.message =~ "AshCredoFixtures.Blog.list_posts!"
    end

    test ":resource suggests 'define :publish' when no resource iface exists" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run do
          Ash.Changeset.for_update(%AshCredoFixtures.Blog.Post{}, :publish, %{})
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source, prefer_interface_scope: :resource)
      assert issue.message =~ "Prefer a code interface on"
      assert issue.message =~ "AshCredoFixtures.Blog.Post"
      assert issue.message =~ "define :publish"
    end

    test ":domain suggests 'define a domain interface for :published' when no domain iface exists" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def run do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      assert [issue] = run_check(UseCodeInterface, source, prefer_interface_scope: :domain)
      assert issue.message =~ "Prefer a code interface on"
      assert issue.message =~ "AshCredoFixtures.Blog"
      assert issue.message =~ "define :some_name, action: :published"
    end
  end

  # ── Configuration: combinations ────────────────────────────────────────────

  describe "configuration combinations" do
    test "both enforce flags false produces no issues at all" do
      sources = [
        # in-domain caller
        """
        defmodule AshCredoFixtures.Blog do
          def a do
            Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
          end
        end
        """,
        # outside-domain caller
        """
        defmodule AshCredoFixtures.Accounts do
          def a do
            Ash.Changeset.for_update(%AshCredoFixtures.Blog.Post{}, :publish, %{})
          end
        end
        """,
        # plain caller
        """
        defmodule SomeController do
          def a do
            Ash.Changeset.for_update(%AshCredoFixtures.Blog.Post{}, :publish, %{})
          end
        end
        """,
        # :not_loadable
        """
        defmodule SomeController do
          def a do
            Ash.read!(Totally.Fake.Module, action: :x)
          end
        end
        """
      ]

      for source <- sources do
        assert [] =
                 run_check(UseCodeInterface, source,
                   enforce_code_interface_in_domain: false,
                   enforce_code_interface_outside_domain: false
                 )
      end
    end

    test "enforce_code_interface_outside_domain false + prefer_interface_scope :resource - only in-domain flagged, suggesting resource" do
      in_domain = """
      defmodule AshCredoFixtures.Blog do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :read)
        end
      end
      """

      outside_domain = """
      defmodule AshCredoFixtures.Accounts do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :read)
        end
      end
      """

      opts = [
        enforce_code_interface_outside_domain: false,
        prefer_interface_scope: :resource
      ]

      assert [issue] = run_check(UseCodeInterface, in_domain, opts)
      assert issue.message =~ "AshCredoFixtures.Blog.Post.all_posts!"

      assert [] = run_check(UseCodeInterface, outside_domain, opts)
    end
  end

  describe "enclosing_domain memoization" do
    test "caches the resolved domain so repeat calls hit the cache" do
      module = AshCredoFixtures.Blog.Changes.Archive
      cache_key = {{CompiledIntrospection, :enclosing_domain}, module}

      refute Cache.member?(cache_key)

      assert CompiledIntrospection.enclosing_domain(module) == AshCredoFixtures.Blog
      assert Cache.member?(cache_key)
      assert CompiledIntrospection.enclosing_domain(module) == AshCredoFixtures.Blog
    end

    test "caches nil for modules with no enclosing domain" do
      module = AshCredoFixtures.Plain
      cache_key = {{CompiledIntrospection, :enclosing_domain}, module}

      refute Cache.member?(cache_key)
      assert CompiledIntrospection.enclosing_domain(module) == nil
      assert Cache.member?(cache_key)
      assert CompiledIntrospection.enclosing_domain(module) == nil
    end
  end
end
