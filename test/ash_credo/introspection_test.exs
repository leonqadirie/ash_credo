defmodule AshCredo.IntrospectionTest do
  use AshCredo.CheckCase

  alias AshCredo.Introspection
  alias AshCredo.Introspection.{Aliases, AshCallScanner, Block}

  @ash_resource """
  defmodule MyApp.Post do
    use Ash.Resource, domain: MyApp.Blog

    attributes do
      uuid_primary_key :id
      attribute :title, :string, public?: true
      attribute :body, :string
      timestamps()
    end

    actions do
      defaults [:read, :destroy]

      create :create do
        primary? true
        accept [:title, :body]
      end
    end
  end
  """

  @ash_domain """
  defmodule MyApp.Blog do
    use Ash.Domain

    resources do
      resource MyApp.Post
    end
  end
  """

  # Spark merges same-named top-level blocks, so the create in the second
  # `actions` block belongs to the same section as the defaults in the first.
  @duplicate_actions_resource """
  defmodule MyApp.Post do
    use Ash.Resource, domain: MyApp.Blog

    actions do
      defaults [:read]
    end

    actions do
      create :create do
        accept [:title]
      end
    end
  end
  """

  @plain_module """
  defmodule MyApp.Utils do
    def hello, do: :world
  end
  """

  defp env_with_alias(directive_source) do
    Aliases.apply_directive(Aliases.base_env(), Code.string_to_quoted!(directive_source), nil)
  end

  defp first_resource_module(source) do
    source
    |> source_file()
    |> Introspection.resource_modules()
    |> hd()
  end

  defp first_domain_module(source) do
    source
    |> source_file()
    |> Introspection.domain_modules()
    |> hd()
  end

  defp first_resource_section(source, section_name) do
    source
    |> first_resource_module()
    |> Introspection.find_dsl_section(section_name)
  end

  defp first_domain_section(source, section_name) do
    source
    |> first_domain_module()
    |> Introspection.find_dsl_section(section_name)
  end

  describe "ash_resource?/1" do
    test "returns true for Ash.Resource modules" do
      assert Introspection.ash_resource?(source_file(@ash_resource))
    end

    test "returns false for non-Ash modules" do
      refute Introspection.ash_resource?(source_file(@plain_module))
    end

    test "returns false for Ash.Domain modules" do
      refute Introspection.ash_resource?(source_file(@ash_domain))
    end
  end

  describe "resource_modules/1" do
    test "returns resource modules in file order" do
      source = """
      defmodule MyApp.Post do
        use Ash.Resource, domain: MyApp.Blog, data_layer: AshPostgres.DataLayer

        attributes do
          uuid_primary_key :id
        end

        defmodule Draft do
          use Ash.Resource, domain: MyApp.Blog

          actions do
            read :read
          end
        end
      end
      """

      [outer, inner] = Introspection.resource_modules(source_file(source))

      assert Introspection.has_data_layer?(outer)
      refute Introspection.has_data_layer?(inner)
    end
  end

  describe "alias-aware use detection" do
    test "resolves a renamed resource alias and preserves use metadata" do
      source = """
      defmodule MyApp.Post do
        alias Ash.Resource, as: Resource
        use Resource, domain: MyApp.Blog, data_layer: AshPostgres.DataLayer
      end
      """

      sf = source_file(source)
      [resource] = Introspection.resource_modules(sf)
      [context] = Introspection.resource_contexts(sf)

      assert Introspection.ash_resource?(sf)
      assert Introspection.ash_resource?(resource)
      assert context.module_ast == resource
      assert context.absolute_segments == [:MyApp, :Post]
      assert context.use_line == 3
      assert context.use_opts == Introspection.use_opts(sf, [:Ash, :Resource])
      assert context.use_opts == Introspection.use_opts(resource, [:Ash, :Resource])
      assert Introspection.find_use_line(sf, [:Ash, :Resource]) == 3
      assert Introspection.find_use_line(resource, [:Ash, :Resource]) == 3
      assert Introspection.has_data_layer?(context)
      assert Introspection.has_data_layer?(resource)

      assert {:use, _, [{:__aliases__, _, [:Resource]}, _]} =
               Enum.at(Block.module_body(resource), 1)
    end

    test "inherits grouped aliases declared outside modules" do
      source = """
      alias Ash.{Resource, Domain}
      defmodule MyApp.Post do
        use Resource, data_layer: :embedded
      end
      defmodule MyApp.Blog do
        use Domain
      end
      """

      sf = source_file(source)
      assert [_] = Introspection.resource_modules(sf)
      assert [_] = Introspection.domain_modules(sf)
      assert Introspection.ash_resource?(sf)
      assert Introspection.ash_domain?(sf)
      assert Introspection.embedded_resource?(sf)
      assert Introspection.use_opts(sf, [:Ash, :Resource]) == [data_layer: :embedded]
      assert Introspection.find_use_line(sf, [:Ash, :Domain]) == 6
    end

    test "resolves relative references through a parent alias" do
      source = """
      alias Ash, as: Framework
      defmodule MyApp.Post do
        use Framework.Resource
      end
      defmodule MyApp.Blog do
        use Framework.Domain
      end
      """

      sf = source_file(source)
      assert [_] = Introspection.resource_contexts(sf)
      assert [_] = Introspection.domain_modules(sf)
    end

    test "inherits aliases in nested modules without leaking child overrides" do
      source = """
      defmodule MyApp do
        alias Ash.Resource, as: Resource
        defmodule Ignored do
          alias Other.Resource, as: Resource
          use Resource
        end
        defmodule Post do
          use Resource, domain: MyApp.Blog
        end
      end
      """

      sf = source_file(source)
      assert [context] = Introspection.resource_contexts(sf)
      assert context.absolute_segments == [:MyApp, :Post]
      assert context.use_line == 8
      assert [context.module_ast] == Introspection.resource_modules(sf)
      assert Introspection.find_use_line(sf, [:Ash, :Resource], context.module_ast) == 8
    end

    test "does not apply aliases declared after a use" do
      source = """
      defmodule MyApp.Post do
        use Resource
        alias Ash.Resource, as: Resource
      end
      """

      sf = source_file(source)
      refute Introspection.ash_resource?(sf)
      assert Introspection.resource_contexts(sf) == []
      assert Introspection.use_opts(sf, [:Ash, :Resource]) == nil
    end

    test "keeps a use resolved before a later alias override" do
      source = """
      defmodule MyApp.Post do
        alias Ash.Resource, as: Resource
        use Resource, domain: MyApp.Blog
        alias Other.Resource, as: Resource
      end
      """

      assert [context] = Introspection.resource_contexts(source_file(source))
      assert context.use_line == 3
    end

    test "does not treat a shadowed Ash namespace as the framework" do
      source = """
      alias Other, as: Ash
      defmodule MyApp.Post do
        use Ash.Resource
      end
      defmodule MyApp.Blog do
        use Ash.Domain
      end
      """

      sf = source_file(source)
      assert Introspection.resource_modules(sf) == []
      assert Introspection.resource_contexts(sf) == []
      assert Introspection.domain_modules(sf) == []
    end

    test "does not leak aliases from functions or branches" do
      source = """
      defmodule MyApp.Post do
        def helper do
          alias Ash.Resource, as: Resource
        end
        if true do
          alias Ash.Domain, as: Domain
        end
        use Resource
        use Domain
      end
      """

      sf = source_file(source)
      assert Introspection.resource_modules(sf) == []
      assert Introspection.domain_modules(sf) == []
    end

    test "only uses direct module-body declarations for resource detection" do
      source = """
      defmodule MyApp do
        alias Ash.Resource, as: Resource
        def helper do
          use Resource
        end
        defmodule Post do
          use Resource
        end
      end
      """

      assert [context] = Introspection.resource_contexts(source_file(source))
      assert context.absolute_segments == [:MyApp, :Post]
    end

    test "cached metadata distinguishes different enclosing alias environments" do
      filename = "aliased_use_memoization.ex"
      body = "defmodule MyApp.Post do\n  use Resource\nend"
      ash_source = source_file("alias Ash.Resource, as: Resource\n" <> body, filename)
      other_source = source_file("alias Other.Resource, as: Resource\n" <> body, filename)

      assert [_] = Introspection.resource_contexts(ash_source)
      assert Introspection.resource_contexts(other_source) == []
      assert [_] = Introspection.resource_contexts(ash_source)
    end
  end

  describe "resource_fragment_contexts/1" do
    test "resolves aliases for the fragment module and its of option" do
      source = """
      alias Spark.Dsl.Fragment, as: Fragment
      alias Ash.{Resource, Domain}
      defmodule MyApp.Relationships do
        use Fragment, of: Resource, authorizers: [Ash.Policy.Authorizer]
      end
      defmodule MyApp.Resources do
        use Fragment, of: Domain
      end
      """

      assert [fragment] = Introspection.resource_fragment_contexts(source_file(source))
      assert fragment.absolute_segments == [:MyApp, :Relationships]
      assert fragment.use_line == 4
      assert [authorizers: _] = fragment.use_opts
    end

    test "returns only fragments of Ash.Resource" do
      source = """
      defmodule MyApp.Post.Calculations do
        use Spark.Dsl.Fragment, of: Ash.Resource, authorizers: [Ash.Policy.Authorizer]
      end

      defmodule MyApp.Blog.Resources do
        use Spark.Dsl.Fragment, of: Ash.Domain
      end

      defmodule MyApp.Post do
        use Ash.Resource, domain: MyApp.Blog
      end
      """

      assert [fragment] = Introspection.resource_fragment_contexts(source_file(source))
      assert fragment.absolute_segments == [:MyApp, :Post, :Calculations]
      assert fragment.use_line == 2
      assert [authorizers: _] = fragment.use_opts
    end
  end

  describe "domain_contexts/1" do
    test "returns each domain's use line and absolute name, in file order" do
      source = """
      defmodule MyApp.Blog do
        @moduledoc false
        use Ash.Domain

        defmodule Archive do
          alias Ash.Domain, as: D
          use D
        end
      end

      defmodule MyApp.Blog.Post do
        use Ash.Resource
      end
      """

      assert [
               %{use_line: 3, absolute_segments: [:MyApp, :Blog]},
               %{use_line: 7, absolute_segments: [:MyApp, :Blog, :Archive]}
             ] = Introspection.domain_contexts(source_file(source))
    end

    test "skips a domain whose module name is not a literal" do
      source = """
      defmodule unquote(name) do
        use Ash.Domain
      end
      """

      assert [] == Introspection.domain_contexts(source_file(source))
    end

    test "returns no context for a file without a domain" do
      assert [] == Introspection.domain_contexts(source_file(@ash_resource))
    end
  end

  describe "resource_contexts/1" do
    test "preserves absolute names and relative descendants inside nested modules" do
      source = """
      defmodule MyApp.Outer do
        defmodule Elixir.Outside.Post do
          use Ash.Resource

          defmodule Draft do
            use Ash.Resource
          end
        end
      end
      """

      assert [
               %{absolute_segments: [:Outside, :Post]},
               %{absolute_segments: [:Outside, :Post, :Draft]}
             ] =
               Introspection.resource_contexts(source_file(source))
    end

    test "returns resource contexts in file order" do
      source = """
      defmodule MyApp.Post do
        use Ash.Resource, domain: MyApp.Blog, data_layer: AshPostgres.DataLayer

        defmodule Draft do
          use Ash.Resource, domain: MyApp.Blog
        end
      end
      """

      [outer, inner] = Introspection.resource_contexts(source_file(source))

      assert Introspection.has_data_layer?(outer)
      refute Introspection.has_data_layer?(inner)
      assert outer.use_line < inner.use_line
    end

    test "expands aliases that are visible in the current lexical scope" do
      source = """
      if true do
        alias MyApp.Blog, as: Blog

        defmodule Blog.Post do
          use Ash.Resource, domain: MyApp.Blog
        end
      end
      """

      [context] = Introspection.resource_contexts(source_file(source))

      assert context.absolute_segments == [:MyApp, :Blog, :Post]
    end

    test "does not leak aliases out of non-module lexical scopes" do
      source = """
      if true do
        alias MyApp.Blog, as: Blog
      end

      defmodule Blog.Post do
        use Ash.Resource, domain: MyApp.Blog
      end
      """

      [context] = Introspection.resource_contexts(source_file(source))

      assert context.absolute_segments == [:Blog, :Post]
    end

    test "memoization discriminates same-filename source files by content" do
      filename = "memoization_test.ex"
      with_resource = source_file(@ash_resource, filename)
      without_resource = source_file(@plain_module, filename)

      assert [%{absolute_segments: [:MyApp, :Post]}] =
               Introspection.resource_contexts(with_resource)

      # Same filename, different content: must not serve the cached contexts.
      assert Introspection.resource_contexts(without_resource) == []

      # Repeated calls serve the memoized value for the matching content.
      assert [%{absolute_segments: [:MyApp, :Post]}] =
               Introspection.resource_contexts(with_resource)
    end
  end

  describe "ash_domain?/1" do
    test "returns true for Ash.Domain modules" do
      assert Introspection.ash_domain?(source_file(@ash_domain))
    end

    test "returns false for non-Ash modules" do
      refute Introspection.ash_domain?(source_file(@plain_module))
    end
  end

  describe "ash_api_call?/2" do
    test "matches direct Ash.* calls" do
      ast = quote(do: Ash.read!(MyApp.User))
      assert AshCallScanner.call?(ast)
    end

    test "matches Ash submodule calls" do
      ast = quote(do: Ash.Query.for_read(MyApp.User, :list))
      assert AshCallScanner.call?(ast)
    end

    test "does not match non-Ash calls" do
      ast = quote(do: SomeOtherLib.run(query))
      refute AshCallScanner.call?(ast)
    end

    test "resolves aliased Ash module" do
      env = env_with_alias("alias Ash, as: A")
      ast = quote(do: A.read!(MyApp.User))
      assert AshCallScanner.call?(ast, env)
    end

    test "resolves aliased Ash submodule" do
      env = env_with_alias("alias Ash.Query, as: Q")
      ast = quote(do: Q.for_read(MyApp.User, :list))
      assert AshCallScanner.call?(ast, env)
    end

    test "does not match aliased non-Ash module" do
      env = env_with_alias("alias SomeOtherLib, as: S")
      ast = quote(do: S.run(query))
      refute AshCallScanner.call?(ast, env)
    end
  end

  describe "ash_api_calls/1" do
    test "finds top-level Ash calls" do
      source = """
      Ash.read!(MyApp.User)
      """

      calls = AshCallScanner.calls(source_file(source))
      assert [{{:., _, [{:__aliases__, _, [:Ash]}, :read!]}, _, [_]}] = calls
    end

    test "finds direct Ash calls" do
      source = """
      defmodule MyApp.Accounts do
        def list_users do
          Ash.read!(MyApp.User)
        end
      end
      """

      calls = AshCallScanner.calls(source_file(source))
      assert [{{:., _, [{:__aliases__, _, [:Ash]}, :read!]}, _, [_]}] = calls
    end

    test "finds aliased Ash calls" do
      source = """
      defmodule MyApp.Accounts do
        alias Ash, as: A

        def list_users do
          A.read!(MyApp.User)
        end
      end
      """

      calls = AshCallScanner.calls(source_file(source))
      # The raw AST keeps the alias spelling; expansion happens at detection.
      assert [{{:., _, [{:__aliases__, _, [:A]}, :read!]}, _, [_]}] = calls
    end

    test "finds function-local aliases before the call site" do
      source = """
      defmodule MyApp.Accounts do
        def list_users do
          alias Ash, as: A
          A.read!(MyApp.User)
        end
      end
      """

      calls = AshCallScanner.calls(source_file(source))
      assert [{{:., _, [{:__aliases__, _, [:A]}, :read!]}, _, [_]}] = calls
    end

    test "finds calls aliased via require ... as:" do
      # `require Ash.Query, as: Query` sets up the alias exactly like
      # `alias Ash.Query, as: Query` - the idiomatic one-liner since
      # Ash.Query.filter/2 is a macro and needs the require anyway.
      source = """
      defmodule MyApp.Accounts do
        require Ash.Query, as: Query

        def adults(q) do
          Query.filter(q, age >= 18)
        end
      end
      """

      assert [{_ast, [:Ash, :Query]}] = AshCallScanner.calls_with_module(source_file(source))
    end

    test "a bare require does not create an alias" do
      source = """
      defmodule MyApp.Accounts do
        require Ash.Query

        def adults(q) do
          Query.filter(q, age >= 18)
        end
      end
      """

      assert [] = AshCallScanner.calls_with_module(source_file(source))
    end

    test "respects alias order at the call site" do
      source = """
      defmodule MyApp.Accounts do
        def before_alias do
          A.read!(MyApp.User)
        end

        alias Ash, as: A

        def after_alias do
          A.read!(MyApp.User)
        end
      end
      """

      calls = AshCallScanner.calls(source_file(source))
      # Only the call after the alias is visible; `before_alias` is not.
      assert [{{:., _, [{:__aliases__, _, [:A]}, :read!]}, _, [_]}] = calls
    end

    test "does not find non-Ash calls" do
      source = """
      defmodule MyApp.Accounts do
        def do_thing do
          SomeOtherLib.run(query)
        end
      end
      """

      calls = AshCallScanner.calls(source_file(source))
      assert calls == []
    end

    test "does not double-count calls in nested modules" do
      source = """
      defmodule MyApp.Accounts do
        def outer_call do
          Ash.read!(MyApp.User)
        end

        defmodule Inner do
          def inner_call do
            Ash.create!(MyApp.Post)
          end
        end
      end
      """

      calls = AshCallScanner.calls(source_file(source))

      assert [
               {{:., _, [{:__aliases__, _, [:Ash]}, :read!]}, _, _},
               {{:., _, [{:__aliases__, _, [:Ash]}, :create!]}, _, _}
             ] = calls
    end

    test "a nested defmodule named Ash shadows the real Ash afterwards" do
      # After `defmodule Ash do ... end` inside MyApp, `Ash` refers to
      # `MyApp.Ash` for the rest of the body - the call is not an Ash
      # API call and must not be collected.
      source = """
      defmodule MyApp do
        defmodule Ash do
          def read!(resource), do: resource
        end

        def go do
          Ash.read!(MyApp.User)
        end
      end
      """

      assert AshCallScanner.calls(source_file(source)) == []
    end

    test "a dotted nested defmodule aliases its first segment" do
      # `defmodule Ash.Helpers` inside MyApp defines `MyApp.Ash.Helpers`
      # and aliases `Ash` to `MyApp.Ash`, so a later `Ash.read!` is
      # `MyApp.Ash.read!`, not the real Ash.
      source = """
      defmodule MyApp do
        defmodule Ash.Helpers do
          def noop, do: :ok
        end

        def go do
          Ash.read!(MyApp.User)
        end
      end
      """

      assert AshCallScanner.calls(source_file(source)) == []
    end

    test "the defmodule-created alias does not leak past the enclosing module" do
      source = """
      defmodule MyApp do
        defmodule Ash do
          def read!(resource), do: resource
        end
      end

      defmodule MyApp.Accounts do
        def go do
          Ash.read!(MyApp.User)
        end
      end
      """

      assert [{{:., _, [{:__aliases__, _, [:Ash]}, :read!]}, _, _}] =
               AshCallScanner.calls(source_file(source))
    end
  end

  describe "ash_api_calls_with_module/1" do
    test "keeps absolute enclosing module paths in call contexts" do
      source = """
      defmodule MyApp.Outer do
        defmodule Elixir.Outside.Accounts do
          alias __MODULE__.User
          def list_users, do: Ash.read!(User)
        end

        def list_users, do: Ash.read!(MyApp.User)
      end
      """

      assert [inner, outer] = AshCallScanner.calls_with_context(source_file(source))
      assert inner.enclosing_module_segments == [:Outside, :Accounts]
      assert Aliases.expand_alias([:User], inner.env) == [:Outside, :Accounts, :User]
      assert outer.enclosing_module_segments == [:MyApp, :Outer]
      assert Aliases.expand_alias([:User], outer.env) == [:User]
    end

    test "uses the implementation identity inside defimpl bodies" do
      source = """
      defmodule MyApp.Outer do
        defprotocol Proto do
          def x(value)
        end

        defimpl Inspect, for: Foo do
          def x, do: Ash.read!(__MODULE__)
        end

        def list_users, do: Ash.read!(MyApp.User)
      end
      """

      assert [impl, outer] = AshCallScanner.calls_with_context(source_file(source))
      assert impl.enclosing_module_segments == [:Inspect, :Foo]
      assert outer.enclosing_module_segments == [:MyApp, :Outer]
      assert Aliases.expand_alias([:Proto], outer.env) == [:MyApp, :Outer, :Proto]
    end

    test "returns expanded module segments for aliased calls" do
      source = """
      defmodule MyApp.Accounts do
        def list_users do
          alias Ash.Query, as: Q
          Q.for_read(MyApp.User, :published)
        end
      end
      """

      [{call_ast, expanded_module}] =
        source
        |> source_file()
        |> AshCallScanner.calls_with_module()

      assert expanded_module == [:Ash, :Query]

      assert match?(
               {{:., _, [{:__aliases__, _, [:Q]}, :for_read]}, _, _},
               call_ast
             )
    end

    test "does not leak function-local aliases across sibling functions" do
      source = """
      defmodule MyApp.Accounts do
        def with_alias do
          alias Ash, as: A
          A.read!(MyApp.User)
        end

        def without_alias do
          A.read!(MyApp.User)
        end
      end
      """

      calls = AshCallScanner.calls_with_module(source_file(source))
      assert [{{{:., _, [{:__aliases__, _, [:A]}, :read!]}, _, _}, [:Ash]}] = calls
    end

    test "an alias in a case subject stays visible after the case" do
      source = """
      defmodule MyApp.Accounts do
        def list(x) do
          case (alias Ash, as: A; x) do
            _ -> :ok
          end

          A.read!(x)
        end
      end
      """

      assert [{_ast, [:Ash]}] = AshCallScanner.calls_with_module(source_file(source))
    end

    test "an alias in an if condition shadows an outer alias after the if" do
      source = """
      defmodule MyApp.Accounts do
        alias Ash, as: A

        def list(x) do
          if (alias MyApp.Other, as: A; x), do: :ok
          A.read!(x)
        end
      end
      """

      assert [] = AshCallScanner.calls_with_module(source_file(source))
    end

    test "an alias in a with clause does not leak past the with" do
      source = """
      defmodule MyApp.Accounts do
        def list(x) do
          with alias(Ash, as: A), do: :ok
          A.read!(x)
        end
      end
      """

      assert [] = AshCallScanner.calls_with_module(source_file(source))
    end

    test "an alias in a default argument stays inside that default expression" do
      source = """
      defmodule MyApp.Accounts do
        def first(x \\\\ (alias Ash, as: A; A.read!(:in_default))), do: A.read!(x)
        def second(a \\\\ (alias Ash, as: A; 1), b \\\\ A.read!(a)), do: b
        def later(x), do: A.read!(x)
      end
      """

      file = source_file(source)
      assert [%{args: [:in_default]}] = AshCallScanner.calls_with_context(file)
      assert [{{_, _, [:in_default]}, [:Ash]}] = AshCallScanner.calls_with_module(file)
    end

    test "an alias in a for filter does not shadow an outer alias past the for" do
      source = """
      defmodule MyApp.Accounts do
        alias Ash, as: A

        def list(xs) do
          for x <- xs, alias(MyApp.Other, as: A), do: x
          A.read!(xs)
        end
      end
      """

      assert [{_ast, [:Ash]}] = AshCallScanner.calls_with_module(source_file(source))
    end
  end

  describe "ash_api_calls_with_context/1" do
    test "returns normalized args, visible aliases, and straight-line bindings" do
      source = """
      defmodule MyApp.Admin do
        alias Ash.Query, as: Q

        def archive_all do
          query = Q.for_read(MyApp.Post, :published)

          query
          |> Ash.bulk_update(:archive, %{})
        end
      end
      """

      calls = AshCallScanner.calls_with_context(source_file(source))

      bulk_update =
        Enum.find(calls, fn %{call_ast: {{:., _, [_module, fun_name]}, _, _args}} ->
          fun_name == :bulk_update
        end)

      assert bulk_update.expanded_module == [:Ash]
      assert [{:query, _, nil}, :archive, {:%{}, _, []}] = bulk_update.args
      assert Aliases.expand_alias([:Q], bulk_update.env) == [:Ash, :Query]

      assert match?(
               {{:., _, [{:__aliases__, _, [:Q]}, :for_read]}, _, _},
               Map.fetch!(bulk_update.bindings, {:query, nil})
             )
    end

    test "a nested module with clauses ends at its own body" do
      source = """
      defmodule MyApp.Post do
        defmodule Helper do
          def run(x), do: Enum.map(x, fn {:ok, y} -> y end)
        end

        def list, do: Ash.read!(__MODULE__)
      end
      """

      assert [call] = AshCallScanner.calls_with_context(source_file(source))
      assert call.enclosing_module_segments == [:MyApp, :Post]
    end

    test "does not record bindings introduced inside branches" do
      source = """
      defmodule MyApp.Admin do
        def archive_all do
          if ready?() do
            query = Ash.Query.for_read(MyApp.Post, :published)
            Ash.bulk_update(query, :archive, %{})
          end

          Ash.bulk_update(query, :archive, %{})
        end
      end
      """

      calls =
        source
        |> source_file()
        |> AshCallScanner.calls_with_context()
        |> Enum.filter(fn %{call_ast: {{:., _, [_module, fun_name]}, _, _args}} ->
          fun_name == :bulk_update
        end)

      [inside_branch, after_branch] = calls

      refute Map.has_key?(inside_branch.bindings, {:query, nil})
      refute Map.has_key?(after_branch.bindings, {:query, nil})
    end

    test "resolves function-local aliases before the call site" do
      source = """
      defmodule MyApp.Admin do
        def read_posts do
          alias Ash, as: A
          A.read!(MyApp.Post)
        end
      end
      """

      [%{call_ast: call_ast, expanded_module: expanded_module, env: env}] =
        AshCallScanner.calls_with_context(source_file(source))

      assert expanded_module == [:Ash]
      assert Aliases.expand_alias([:A], env) == [:Ash]

      assert match?(
               {{:., _, [{:__aliases__, _, [:A]}, :read!]}, _, _},
               call_ast
             )
    end
  end

  describe "find_dsl_section/2" do
    test "finds the attributes section" do
      result = first_resource_section(@ash_resource, :attributes)
      assert {:attributes, _, _} = result
    end

    test "finds the actions section" do
      result = first_resource_section(@ash_resource, :actions)
      assert {:actions, _, _} = result
    end

    test "returns nil for missing section" do
      assert nil == first_resource_section(@ash_resource, :policies)
    end

    test "finds domain sections from the explicit domain module" do
      assert {:resources, _, _} = first_domain_section(@ash_domain, :resources)
    end

    test "raises on source files to avoid ambiguous lookups" do
      sf = source_file(@ash_resource)

      assert_raise ArgumentError,
                   ~r/find_dsl_section\/2 no longer accepts a SourceFile/,
                   fn ->
                     Introspection.find_dsl_section(sf, :attributes)
                   end
    end

    test "only inspects the given module body" do
      source = """
      defmodule MyApp.Post do
        use Ash.Resource, domain: MyApp.Blog

        defmodule Draft do
          use Ash.Resource, domain: MyApp.Blog

          actions do
            read :read
          end
        end
      end
      """

      [outer, inner] = Introspection.resource_modules(source_file(source))

      assert nil == Introspection.find_dsl_section(outer, :actions)
      assert {:actions, _, _} = Introspection.find_dsl_section(inner, :actions)
    end

    test "returns the first block when the section is declared twice" do
      first = first_resource_section(@duplicate_actions_resource, :actions)

      assert {:actions, meta, _} = first
      assert meta[:line] == 4
    end
  end

  describe "find_dsl_sections/2" do
    test "returns all same-named top-level blocks in source order" do
      sections =
        @duplicate_actions_resource
        |> first_resource_module()
        |> Introspection.find_dsl_sections(:actions)

      assert [{:actions, first_meta, _}, {:actions, second_meta, _}] = sections
      assert first_meta[:line] < second_meta[:line]
    end

    test "returns an empty list for a missing section" do
      sections =
        @ash_resource
        |> first_resource_module()
        |> Introspection.find_dsl_sections(:policies)

      assert [] == sections
    end

    test "finds entities declared in a later duplicate block" do
      sections =
        @duplicate_actions_resource
        |> first_resource_module()
        |> Introspection.find_dsl_sections(:actions)

      assert Introspection.has_entity?(sections, :create)
      assert [{:create, _, [:create | _]}] = Introspection.entities(sections, :create)
      assert [{:create, _, _}] = Introspection.action_entities(sections)
    end

    test "raises on source files to avoid ambiguous lookups" do
      sf = source_file(@ash_resource)

      assert_raise ArgumentError,
                   ~r/find_dsl_sections\/2 does not accept a SourceFile/,
                   fn ->
                     Introspection.find_dsl_sections(sf, :attributes)
                   end
    end
  end

  describe "has_entity?/2" do
    test "detects entity in section" do
      attrs = first_resource_section(@ash_resource, :attributes)
      assert Introspection.has_entity?(attrs, :uuid_primary_key)
      assert Introspection.has_entity?(attrs, :timestamps)
    end

    test "returns false for missing entity" do
      attrs = first_resource_section(@ash_resource, :attributes)
      refute Introspection.has_entity?(attrs, :integer_primary_key)
    end

    test "returns false for nil section" do
      refute Introspection.has_entity?(nil, :anything)
    end
  end

  describe "entities/2" do
    test "finds all attribute entities" do
      attrs = first_resource_section(@ash_resource, :attributes)
      attributes = Introspection.entities(attrs, :attribute)
      assert [{:attribute, _, [:title | _]}, {:attribute, _, [:body | _]}] = attributes
    end

    test "returns empty list for nil section" do
      assert [] == Introspection.entities(nil, :attribute)
    end
  end

  describe "use_opts/2" do
    test "extracts opts from use call" do
      sf = source_file(@ash_resource)
      opts = Introspection.use_opts(sf, [:Ash, :Resource])
      assert is_list(opts)
      assert Keyword.has_key?(opts, :domain)
    end

    test "returns nil when use is not found" do
      sf = source_file(@plain_module)
      assert nil == Introspection.use_opts(sf, [:Ash, :Resource])
    end

    test "returns empty list when no opts" do
      source = """
      defmodule Foo do
        use Ash.Resource
      end
      """

      sf = source_file(source)
      assert [] == Introspection.use_opts(sf, [:Ash, :Resource])
    end

    test "extracts opts from the specific module only" do
      source = """
      defmodule MyApp.Post do
        use Ash.Resource, domain: MyApp.Blog, data_layer: AshPostgres.DataLayer

        defmodule Draft do
          use Ash.Resource, domain: MyApp.Blog
        end
      end
      """

      [outer, inner] = Introspection.resource_modules(source_file(source))

      assert Introspection.has_data_layer?(outer)
      refute Introspection.has_data_layer?(inner)
    end
  end

  describe "section_line/1" do
    test "returns line number for a section" do
      attrs = first_resource_section(@ash_resource, :attributes)
      assert is_integer(Introspection.section_line(attrs))
    end

    test "returns nil for nil" do
      assert nil == Introspection.section_line(nil)
    end
  end

  describe "module_body/1" do
    test "returns top-level statements from a module body" do
      [resource] = Introspection.resource_modules(source_file(@ash_resource))
      body = Block.module_body(resource)
      assert is_list(body)

      {has_use?, has_actions?} =
        Enum.reduce(body, {false, false}, fn node, {use_acc, actions_acc} ->
          {use_acc or match?({:use, _, _}, node), actions_acc or match?({:actions, _, _}, node)}
        end)

      assert has_use?
      assert has_actions?
    end

    test "returns empty list for non-modules" do
      assert [] == Block.module_body(nil)
    end
  end

  describe "resource_context/1" do
    test "returns shared resource metadata" do
      source = """
      defmodule MyApp.Post do
        alias Ash.Policy.Authorizer

        use Ash.Resource,
          domain: MyApp.Blog,
          authorizers: [Authorizer]

        actions do
          read :read
        end
      end
      """

      sf = source_file(source)
      [resource] = Introspection.resource_modules(sf)
      [context] = Introspection.resource_contexts(sf)

      assert context.module_ast == resource
      assert is_integer(context.use_line)
      assert Keyword.has_key?(context.use_opts, :domain)
      assert {:actions, _, _} = Introspection.find_dsl_section(context, :actions)
    end
  end

  describe "resource_section/2" do
    test "finds sections within the given resource context only" do
      source = """
      defmodule MyApp.Post do
        use Ash.Resource, domain: MyApp.Blog

        defmodule Draft do
          use Ash.Resource, domain: MyApp.Blog

          actions do
            read :read
          end
        end
      end
      """

      [outer, inner] = Introspection.resource_contexts(source_file(source))

      assert nil == Introspection.resource_section(outer, :actions)
      assert {:actions, _, _} = Introspection.resource_section(inner, :actions)
    end
  end

  describe "resource_sections/2" do
    test "returns all same-named section blocks from a resource context" do
      [context] = Introspection.resource_contexts(source_file(@duplicate_actions_resource))

      assert [{:actions, _, _}, {:actions, _, _}] =
               Introspection.resource_sections(context, :actions)
    end

    test "returns an empty list for a non-context input" do
      assert [] == Introspection.resource_sections(:not_a_context, :actions)
    end
  end

  describe "resource_issue_line/3" do
    test "prefers the section line when available" do
      [context] = Introspection.resource_contexts(source_file(@ash_resource))
      actions = Introspection.resource_section(context, :actions)

      assert Introspection.section_line(actions) ==
               Introspection.resource_issue_line(context, actions)
    end

    test "falls back to the resource use line when the section is missing" do
      source = """
      defmodule MyApp.Post do
        use Ash.Resource, domain: MyApp.Blog
      end
      """

      [context] = Introspection.resource_contexts(source_file(source))

      assert context.use_line == Introspection.resource_issue_line(context, nil)
    end

    test "falls back to the explicit fallback when no context line exists" do
      assert 7 == Introspection.resource_issue_line(nil, nil, 7)
    end
  end

  describe "section_issue_line/3" do
    test "prefers the section line over the fallback line" do
      actions = first_resource_section(@ash_resource, :actions)

      assert Introspection.section_line(actions) ==
               Introspection.section_issue_line(actions, 99)
    end

    test "falls back to the provided line and then explicit fallback" do
      assert 11 == Introspection.section_issue_line(nil, 11)
      assert 7 == Introspection.section_issue_line(nil, nil, 7)
    end
  end

  describe "action_entities/2" do
    test "returns explicit actions for the requested types" do
      source = """
      defmodule Foo do
        use Ash.Resource

        actions do
          read :read
          create :create
          action :custom
        end
      end
      """

      actions = first_resource_section(source, :actions)

      typed = Introspection.action_entities(actions, [:read, :create])
      assert Enum.map(typed, &Introspection.entity_name/1) == [:read, :create]

      all = Introspection.action_entities(actions)
      assert Enum.map(all, &Introspection.entity_name/1) == [:create, :read, :custom]
    end
  end

  describe "accepting_action_entities/1" do
    test "returns creates, updates, and soft destroys but not hard destroys" do
      # Ash's DefaultAccept transformer resets `accept` to [] on destroys
      # unless `soft?` is true, so only soft destroys have a live accept.
      source = """
      defmodule Foo do
        use Ash.Resource

        actions do
          read :read
          create :create
          update :update
          destroy :hard_destroy
          destroy :archive do
            soft? true
          end
          destroy :archive_inline, soft?: true
        end
      end
      """

      actions = first_resource_section(source, :actions)
      entities = Introspection.accepting_action_entities(actions)

      names = Enum.map(entities, &Introspection.entity_name/1)
      assert names == [:create, :update, :archive, :archive_inline]
    end
  end

  describe "option_occurrences/2" do
    test "returns normalized inline and body option values" do
      ast =
        {:create, [line: 1],
         [:create, [accept: [:title]], [do: {:__block__, [], [{:primary?, [line: 2], [true]}]}]]}

      assert [{[:title], 1}] == Introspection.option_occurrences(ast, :accept)
      assert [{true, 2}] == Introspection.option_occurrences(ast, :primary?)
    end

    test "returns section option values from the do block" do
      source = """
      defmodule Foo do
        use Ash.Resource

        actions do
          default_accept [:name]
        end
      end
      """

      actions = first_resource_section(source, :actions)

      assert [{[:name], line_no}] = Introspection.option_occurrences(actions, :default_accept)
      assert is_integer(line_no)
    end
  end

  describe "entity_opts/1" do
    test "extracts inline keyword opts" do
      attrs = first_resource_section(@ash_resource, :attributes)
      [title | _] = Introspection.entities(attrs, :attribute)
      opts = Introspection.entity_opts(title)
      assert Keyword.has_key?(opts, :public?)
    end

    test "extracts inline opts when entity also has a do block" do
      ast =
        {:create, [line: 1], [:create, [primary?: true], [do: {:accept, [], [[:title]]}]]}

      assert [primary?: true] == Introspection.entity_opts(ast)
    end

    test "extracts inline opts from merged do syntax" do
      ast =
        {:create, [line: 1], [:create, [primary?: true, do: {:accept, [], [[:title]]}]]}

      assert [primary?: true] == Introspection.entity_opts(ast)
    end

    test "returns empty list for entity without opts" do
      assert [] == Introspection.entity_opts({:timestamps, [line: 1], []})
    end

    test "excludes :do key from opts" do
      ast = {:create, [line: 1], [:create, [do: {:accept, [], [[:title]]}]]}
      refute Keyword.has_key?(Introspection.entity_opts(ast), :do)
    end
  end

  describe "entity_has_opt?/3" do
    test "detects inline opt value" do
      attrs = first_resource_section(@ash_resource, :attributes)
      [title | _] = Introspection.entities(attrs, :attribute)
      assert Introspection.entity_has_opt?(title, :public?, true)
      refute Introspection.entity_has_opt?(title, :public?, false)
    end

    test "detects inline opt value when entity also has a do block" do
      ast =
        {:create, [line: 1], [:create, [primary?: true], [do: {:accept, [], [[:title]]}]]}

      assert Introspection.entity_has_opt?(ast, :primary?, true)
    end

    test "detects opt in do block" do
      actions = first_resource_section(@ash_resource, :actions)
      [create] = Introspection.entities(actions, :create)
      assert Introspection.entity_has_opt?(create, :primary?, true)
    end
  end

  describe "entity_has_opt_key?/2" do
    test "detects inline opt key" do
      attrs = first_resource_section(@ash_resource, :attributes)
      [title | _] = Introspection.entities(attrs, :attribute)
      assert Introspection.entity_has_opt_key?(title, :public?)
      refute Introspection.entity_has_opt_key?(title, :sensitive?)
    end

    test "detects opt key in do block" do
      actions = first_resource_section(@ash_resource, :actions)
      [create] = Introspection.entities(actions, :create)
      assert Introspection.entity_has_opt_key?(create, :primary?)
    end
  end

  describe "entity_name/1" do
    test "extracts atom name from entity" do
      actions = first_resource_section(@ash_resource, :actions)
      [create] = Introspection.entities(actions, :create)
      assert :create == Introspection.entity_name(create)
    end

    test "returns nil for non-entity" do
      assert nil == Introspection.entity_name(:not_an_entity)
    end
  end

  describe "entity_label/1" do
    test "formats an atom name" do
      assert "calculate :mine" ==
               Introspection.entity_label(quote(do: calculate(:mine, :boolean)))
    end

    test "formats a non-atom name as source text" do
      assert "calculate @name" ==
               Introspection.entity_label(quote(do: calculate(@name, :boolean)))
    end

    test "falls back to the call name without a name argument" do
      assert "calculate" == Introspection.entity_label(quote(do: calculate()))
    end
  end

  describe "section_body/1" do
    test "returns statements from section" do
      attrs = first_resource_section(@ash_resource, :attributes)
      body = Introspection.section_body(attrs)
      assert is_list(body)
      refute Enum.empty?(body)
    end

    test "returns empty list for nil" do
      assert [] == Introspection.section_body(nil)
    end
  end

  describe "section_has_entries?/1" do
    test "returns true for non-empty section" do
      attrs = first_resource_section(@ash_resource, :attributes)
      assert Introspection.section_has_entries?(attrs)
    end

    test "returns false for nil" do
      refute Introspection.section_has_entries?(nil)
    end
  end

  describe "default_action_entries/1" do
    test "extracts entries from defaults call" do
      source = """
      defmodule Foo do
        use Ash.Resource

        actions do
          defaults [:read, create: :*]
        end
      end
      """

      actions = first_resource_section(source, :actions)
      [defaults] = Introspection.entities(actions, :defaults)
      entries = Introspection.default_action_entries(defaults)
      assert :read in entries
      assert {:create, :*} in entries
    end

    test "returns empty list for non-defaults" do
      assert [] == Introspection.default_action_entries(:not_defaults)
    end
  end

  describe "default_action_has_value?/3" do
    test "detects action type with specific value" do
      source = """
      defmodule Foo do
        use Ash.Resource

        actions do
          defaults [:read, create: :*]
        end
      end
      """

      actions = first_resource_section(source, :actions)
      [defaults] = Introspection.entities(actions, :defaults)
      assert Introspection.default_action_has_value?(defaults, :create, :*)
      refute Introspection.default_action_has_value?(defaults, :update, :*)
    end
  end

  describe "policy_entities/1" do
    test "finds top-level policy and bypass" do
      source = """
      defmodule Foo do
        use Ash.Resource

        policies do
          policy action_type(:read) do
            authorize_if always()
          end

          bypass action_type(:destroy) do
            authorize_if always()
          end
        end
      end
      """

      policies = first_resource_section(source, :policies)
      entities = Introspection.policy_entities(policies)
      assert [{:policy, _, _}, {:bypass, _, _}] = entities
    end

    test "finds policies nested inside policy_group" do
      source = """
      defmodule Foo do
        use Ash.Resource

        policies do
          policy_group do
            policy action_type(:read) do
              authorize_if always()
            end
          end
        end
      end
      """

      policies = first_resource_section(source, :policies)
      entities = Introspection.policy_entities(policies)
      assert [{:policy, _, _}] = entities
    end

    test "returns empty list for nil" do
      assert [] == Introspection.policy_entities(nil)
    end
  end

  describe "policy_entities_with_conditions/1" do
    test "accumulates group conditions across nested policy_groups, outermost first" do
      source = """
      defmodule Foo do
        use Ash.Resource

        policies do
          policy action_type(:read) do
            authorize_if always()
          end

          policy_group actor_attribute_equals(:role, :admin) do
            policy_group actor_present() do
              policy do
                authorize_if always()
              end
            end
          end
        end
      end
      """

      policies = first_resource_section(source, :policies)

      assert [
               {{:policy, _, _}, []},
               {{:policy, _, _},
                [{:actor_attribute_equals, _, [:role, :admin]}, {:actor_present, _, _}]}
             ] = Introspection.policy_entities_with_conditions(policies)
    end

    test "returns empty list for nil" do
      assert [] == Introspection.policy_entities_with_conditions(nil)
    end
  end

  describe "entity_body/1" do
    test "extracts body statements from entity with do block" do
      actions = first_resource_section(@ash_resource, :actions)
      [create] = Introspection.entities(actions, :create)
      body = Introspection.entity_body(create)
      assert is_list(body)
      refute Enum.empty?(body)
    end

    test "returns empty list for entity without do block" do
      assert [] == Introspection.entity_body({:timestamps, [line: 1], []})
    end

    test "returns empty list for nil" do
      assert [] == Introspection.entity_body(nil)
    end
  end

  describe "find_use_line/2" do
    test "returns line number of use call" do
      sf = source_file(@ash_resource)
      line = Introspection.find_use_line(sf, [:Ash, :Resource])
      assert is_integer(line)
    end

    test "returns nil when use not found" do
      sf = source_file(@plain_module)
      assert nil == Introspection.find_use_line(sf, [:Ash, :Resource])
    end
  end

  describe "has_data_layer?/1" do
    test "returns true for non-embedded data layers" do
      source = """
      defmodule MyApp.Post do
        use Ash.Resource, domain: MyApp.Blog, data_layer: AshPostgres.DataLayer
      end
      """

      assert Introspection.has_data_layer?(source_file(source))
    end

    test "works with resource context" do
      source = """
      defmodule MyApp.Post do
        use Ash.Resource, domain: MyApp.Blog, data_layer: AshPostgres.DataLayer
      end
      """

      [context] = Introspection.resource_contexts(source_file(source))

      assert {:__aliases__, _, [:AshPostgres, :DataLayer]} =
               Introspection.resource_data_layer(context)

      assert Introspection.has_data_layer?(context)
      refute Introspection.embedded_resource?(context)
    end

    test "returns false for embedded resources" do
      source = """
      defmodule MyApp.Post do
        use Ash.Resource, data_layer: :embedded
      end
      """

      sf = source_file(source)

      refute Introspection.has_data_layer?(sf)
      assert Introspection.embedded_resource?(sf)
    end

    test "detects embedded resources from resource context" do
      source = """
      defmodule MyApp.Post do
        use Ash.Resource, data_layer: :embedded
      end
      """

      [context] = Introspection.resource_contexts(source_file(source))

      refute Introspection.has_data_layer?(context)
      assert Introspection.embedded_resource?(context)
    end
  end

  describe "fallback clauses and module-AST arities" do
    test "ash_resource?/1 and ash_domain?/1 accept a bare module AST" do
      resource = module_ast("defmodule P do\n  use Ash.Resource\nend")
      domain = module_ast("defmodule D do\n  use Ash.Domain\nend")

      assert Introspection.ash_resource?(resource)
      refute Introspection.ash_domain?(resource)
      assert Introspection.ash_domain?(domain)
      refute Introspection.ash_resource?(domain)
    end

    test "use_opts/2 extracts options from a bare module AST" do
      ast = module_ast("defmodule P do\n  use Ash.Resource, domain: MyApp.Blog\nend")
      opts = Introspection.use_opts(ast, [:Ash, :Resource])

      assert Keyword.has_key?(opts, :domain)
    end

    test "resource_data_layer/1 returns nil when the source has no `use`" do
      sf = source_file("defmodule Plain do\n  def hi, do: :ok\nend")

      assert Introspection.resource_data_layer(sf) == nil
      refute Introspection.embedded_resource?(sf)
      refute Introspection.has_data_layer?(sf)
    end

    test "module_line_count/1 returns nil for a non-defmodule input" do
      assert Introspection.module_line_count(:not_a_module) == nil
    end

    test "resource_section/2 returns nil for a non-context input" do
      assert Introspection.resource_section(:not_a_context, :attributes) == nil
    end

    test "entity_opts/1 returns [] for a non-entity input" do
      assert Introspection.entity_opts(:not_a_tuple) == []
    end

    test "option_occurrences/2 returns [] for a non-entity input" do
      assert Introspection.option_occurrences(:not_a_tuple, :anything) == []
    end

    test "option_values/2 reads a multi-argument option from an entity's do block" do
      ast = module_ast("entity do\n  opt 1, 2\nend")

      assert Introspection.option_values(ast, :opt) == [[1, 2]]
    end
  end

  defp module_ast(src), do: Code.string_to_quoted!(src)
end
