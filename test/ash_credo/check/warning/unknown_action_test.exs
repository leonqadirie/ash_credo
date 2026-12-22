defmodule AshCredo.Check.Warning.UnknownActionTest do
  use AshCredo.CheckCase, clear_cache: true

  alias AshCredo.Check.Warning.UnknownAction

  # Tests reference the real fixture `AshCredoFixtures.Blog.Post`, which has
  # actions `:read` (primary), `:published`, `:draft`, `:publish`, `:archive`,
  # `:create`, `:update`, `:destroy`. The check resolves the resource via
  # `Compiled.inspect_module/1` and then asks `Compiled.action/2` whether
  # the literal action exists.

  describe "unknown action detection" do
    test "emits an issue with a jaro-distance suggestion for a near-miss typo" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :publishd)
        end
      end
      """

      assert [issue] = run_check(UnknownAction, source)
      assert issue.message =~ "Unknown action"
      assert issue.message =~ ":publishd"
      assert issue.message =~ "Did you mean"
      assert issue.message =~ ":published"
      assert issue.trigger == "Ash.read!"
      assert issue.line_no == 3
    end

    test "omits the hint when no close match exists" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :xyzzyqqq)
        end
      end
      """

      assert [issue] = run_check(UnknownAction, source)
      assert issue.message =~ "Unknown action"
      assert issue.message =~ ":xyzzyqqq"
      refute issue.message =~ "Did you mean"
    end

    test "does not emit when the action exists on the resource" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list do
          Ash.read!(AshCredoFixtures.Blog.Post, action: :published)
        end
      end
      """

      assert [] = run_check(UnknownAction, source)
    end

    test "fires for Ash.read_one and Ash.read_first variants" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def a, do: Ash.read_one(AshCredoFixtures.Blog.Post, action: :publishd)
        def b, do: Ash.read_one!(AshCredoFixtures.Blog.Post, action: :publishd)
        def c, do: Ash.read_first(AshCredoFixtures.Blog.Post, action: :publishd)
        def d, do: Ash.read_first!(AshCredoFixtures.Blog.Post, action: :publishd)
      end
      """

      assert Enum.map(run_check(UnknownAction, source), & &1.trigger) == [
               "Ash.read_one",
               "Ash.read_one!",
               "Ash.read_first",
               "Ash.read_first!"
             ]
    end

    test "Ash.get/3 still reads the action from options after a keyword identifier" do
      source = """
      defmodule AshCredoFixtures.Accounts do
        def find do
          Ash.get!(
            AshCredoFixtures.Accounts.Account,
            [action: "activate"],
            action: :readd
          )
        end
      end
      """

      assert [issue] = run_check(UnknownAction, source)
      assert issue.trigger == "Ash.get!"
      assert issue.message =~ ":readd"
      assert issue.message =~ ":read"
    end

    test "fires for an Ash.Query.for_read builder (pattern D)" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def query do
          Ash.Query.for_read(AshCredoFixtures.Blog.Post, :nope)
        end
      end
      """

      assert [issue] = run_check(UnknownAction, source)
      assert issue.message =~ "Unknown action"
      assert issue.message =~ ":nope"
      assert issue.trigger == "Ash.Query.for_read"
    end

    test "fires for a builder aliased via require ... as:" do
      # `require Ash.Query, as: Query` sets up the alias like
      # `alias Ash.Query, as: Query`, so the call must resolve the same way.
      source = """
      defmodule AshCredoFixtures.Blog do
        require Ash.Query, as: Query

        def query do
          Query.for_read(AshCredoFixtures.Blog.Post, :nope)
        end
      end
      """

      assert [issue] = run_check(UnknownAction, source)
      assert issue.message =~ "Unknown action"
      assert issue.message =~ ":nope"
      assert issue.trigger == "Ash.Query.for_read"
    end

    test "fires for an Ash.Changeset.for_create builder (pattern D)" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def build do
          Ash.Changeset.for_create(AshCredoFixtures.Blog.Post, :nope)
        end
      end
      """

      assert [issue] = run_check(UnknownAction, source)
      assert issue.message =~ "Unknown action"
      assert issue.message =~ ":nope"
      assert issue.trigger == "Ash.Changeset.for_create"
    end

    test "finds the resource of a bulk update or destroy" do
      for {args, found?} <- [
            {"Post, :nope, %{}", true},
            {"__MODULE__, :nope, %{}", true},
            {"xs, :nope, %{}, resource: Post", true},
            {"xs, :nope, %{}, return_errors?: true", false},
            {"Post, :nope, %{}, resource: dynamic", false},
            # `:activate` exists on Account only, and the option wins.
            {"Post, :activate, %{}, resource: AshCredoFixtures.Accounts.Account", false},
            {"Post, :archive, %{}, resource: nil", false}
          ],
          fun <- ["bulk_update", "bulk_destroy!"] do
        source = """
        defmodule AshCredoFixtures.Blog.Post do
          alias AshCredoFixtures.Blog.Post
          def run(xs, dynamic), do: {Ash.#{fun}(#{args}), xs, dynamic}
        end
        """

        issues = run_check(UnknownAction, source)
        assert {args, issues != []} == {args, found?}
      end
    end

    test "reads the action option of create, update and destroy like Ash does" do
      for {call, found?} <- [
            {"Ash.create!(Post, action: :nope)", true},
            {"Ash.create(Post, params, action: :nope)", true},
            {"Post |> Ash.create!(params, action: :nope)", true},
            {"Ash.create!(Post, [action: :nope], [])", true},
            {"Ash.update!(%Post{}, action: :nope)", true},
            {"Ash.update(post, params, action: :nope)", true},
            {"Ash.destroy!(post, action: :nope)", true},
            # Here `:action` is an attribute in the params.
            {"Ash.create!(Post, %{action: :nope})", false},
            {"Ash.create!(Post, [action: :nope], actor: params)", false},
            # The third argument may hold options, so the role is unknown.
            {"Ash.create!(Post, [action: :nope], params)", false},
            {"Ash.create!(Post, params)", false},
            {"Ash.create!(Post, params, action: params)", false},
            {"Ash.create!(Post, params, action: :create)", false},
            {"Ash.update!(post, action: :archive)", false},
            {"Ash.destroy(params, action: :nope)", false}
          ] do
        assert {call, unknown_nope?(call)} == {call, found?}
      end
    end

    test "checks an explicit read action on a traced query" do
      for {call, found?} <- [
            {"Ash.read!(Ash.Query.new(Post), action: :nope)", true},
            {"Post |> Ash.Query.limit(1) |> Ash.read_one!(action: :nope)", true},
            {"Ash.stream!(Ash.Query.new(Post), action: :nope)", true},
            {"Ash.read!(Ash.Query.new(Post), action: :published)", false},
            {"Ash.read!(Ash.Query.new(Post))", false},
            {"Ash.read!(params, action: :nope)", false},
            # `Ash.get` takes no query, and this keyword list is the identifier.
            {"Ash.get!(Ash.Query.new(Post), action: :nope)", false}
          ] do
        assert {call, unknown_nope?(call)} == {call, found?}
      end
    end

    defp unknown_nope?(call) do
      case nope_messages(call) do
        [] -> false
        [message] -> message =~ "Unknown action `:nope` on `AshCredoFixtures.Blog.Post`"
      end
    end

    defp nope_messages(call) do
      source = """
      defmodule AshCredoFixtures.Blog do
        alias AshCredoFixtures.Blog.Post

        def run(params, id) do
          post = Ash.get!(Post, id)
          #{call}
        end
      end
      """

      UnknownAction |> run_check(source) |> Enum.map(& &1.message)
    end

    test "does not trace a variable that is bound again out of the scanner's reach" do
      for {body, found?} <- [
            # Each of these updates a different record than the `post` above.
            {"{:ok, post} = other(); UPDATE", false},
            {"{:ok, {:some, post}} = other(); UPDATE", false},
            {"%{owner: post} = Ash.get!(Post, id); UPDATE", false},
            {"[post | _] = other(); UPDATE", false},
            {"Enum.each(xs, fn post -> UPDATE end)", false},
            {"Enum.each(xs, fn {_, post} when post != nil -> UPDATE end)", false},
            {"for post <- xs, do: UPDATE", false},
            {"for {_, post} <- xs, do: UPDATE", false},
            {"for x <- xs, post = other(x), do: UPDATE", false},
            {"for x <- xs, reduce: id do post -> UPDATE end", false},
            {"case other() do {:ok, post} when post != nil -> UPDATE end", false},
            {"with {:ok, post} <- other(), do: UPDATE", false},
            {"with post = other(), do: UPDATE", false},
            {"with :ok <- other() do :ok else {:error, post} -> UPDATE end", false},
            {"receive do {:post, post} -> UPDATE end", false},
            {"try do other() rescue post -> UPDATE end", false},
            {"cond do post = other() -> UPDATE end", false},
            {"if id do post = other(); UPDATE end", false},
            # Unlike a branch body, a subject binds for the code that follows.
            {"if post = other(), do: post; UPDATE", false},
            {"case post = other() do _ -> post end; UPDATE", false},
            # These still update the `post` above.
            {"with {:ok, post} <- UPDATE, do: post", true},
            {"case UPDATE do {:ok, post} -> post end", true},
            {"case other() do {:ok, post} -> post; _ -> UPDATE end", true},
            {"case other() do x when x != post -> UPDATE end", true},
            {"case other() do ^post -> UPDATE end", true},
            {"cond do is_struct(post) -> UPDATE end", true},
            {"if id, do: UPDATE", true},
            {"Enum.map(xs, fn {_, post} -> post end); UPDATE", true},
            {"for post <- xs, do: post; UPDATE", true},
            {"{:ok, x} = other(post); UPDATE", true}
          ] do
        body = String.replace(body, "UPDATE", "Ash.update(post, %{}, action: :nope)")
        assert {body, unknown_nope?(body)} == {body, found?}
      end
    end

    test "a copied variable keeps its origin when the source is bound again" do
      for {body, resources} <- [
            {"other = post; post = FIGURE; UPDATE", ["Post"]},
            {"copy = post; other = copy; copy = FIGURE; post = FIGURE; UPDATE", ["Post"]},
            {"other = post; other = FIGURE; UPDATE", ["Figure"]},
            # Nothing is known about `params` when it is copied.
            {"other = params; params = Ash.get!(Post, id); UPDATE", []},
            {"other = post; other = params; UPDATE", []}
          ] do
        body =
          body
          |> String.replace("FIGURE", "Ash.get!(AshCredoFixtures.Blog.Figure, id)")
          |> String.replace("UPDATE", "Ash.update(other, %{}, action: :nope)")

        messages =
          for resource <- resources do
            "Unknown action `:nope` on `AshCredoFixtures.Blog.#{resource}` " <>
              "(called via `Ash.update/3`)."
          end

        assert {body, nope_messages(body)} == {body, messages}
      end
    end

    test "is silent for a resource-first builder naming a real action" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def build do
          Ash.Changeset.for_create(AshCredoFixtures.Blog.Post, :create)
        end
      end
      """

      assert [] = run_check(UnknownAction, source)
    end

    test "is silent for plain Elixir modules and non-Ash calls" do
      source = """
      defmodule MyApp.Utils do
        def hello, do: :world
      end
      """

      assert [] = run_check(UnknownAction, source)
    end

    test "reports an unloadable resource once per run" do
      source = """
      defmodule AshCredoFixtures.Blog do
        def list(params) do
          Ash.read!(Totally.Fake.Resource)
          Ash.read!(Totally.Fake.Resource, action: :publishd)
          Ash.create!(Totally.Fake.Resource, params, action: :publishd)
        end
      end
      """

      assert [issue] = run_check(UnknownAction, source)
      assert issue.line_no == 4
      assert issue.trigger == "Ash.read!"
      assert issue.message =~ "Could not load `Totally.Fake.Resource` to check action `:publishd`"
      assert issue.message =~ "disable `UnknownAction`"

      # The other compiled checks share the deduplication.
      assert [] = run_check(AshCredo.Check.Refactor.UseCodeInterface, source)
    end

    test "is silent about an unloadable resource without a named action, and in scripts" do
      call = fn args -> "defmodule M do\n  def f, do: Ash.read!(#{args})\nend" end

      assert [] = run_check(UnknownAction, call.("Totally.Fake.Resource"))

      # `mix compile` does not build the resources a script defines.
      script = source_file(call.("Totally.Fake.Resource, action: :x"), "test/blog_test.exs")
      assert [] = UnknownAction.run(script, [])
    end
  end
end
