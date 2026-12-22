defmodule AshCredo.Check.Warning.PinnedTimeInExpression do
  use Credo.Check,
    base_priority: :high,
    category: :warning,
    tags: [:ash],
    explanations: [
      check: """
      Using `^Date.utc_today()` or `^DateTime.utc_now()` inside an Ash
      expression freezes the value at compile time. The pinned value never
      changes after compilation, leading to subtle bugs that only show up
      after time passes.

      Use Ash's built-in expression functions instead:

          # Bad - frozen at compile time
          filter expr(start_date <= ^Date.utc_today())

          # Good - evaluated at runtime
          filter expr(start_date <= today())

          # Bad
          filter expr(inserted_at >= ^DateTime.utc_now())

          # Good
          filter expr(inserted_at >= now())

      The same applies to a time call nested in a larger pinned value:

          # Bad
          filter expr(inserted_at >= ^DateTime.add(DateTime.utc_now(), -7, :day))

          # Good
          filter expr(inserted_at >= ago(7, :day))

      Only expressions in DSL position are checked. Inside function
      bodies and anonymous functions the pin is re-evaluated on every call
      (`Ash.Expr.expr/1` splices the pinned code into its call site), so
      the value is not frozen there and is not flagged.
      """
    ]

  alias AshCredo.Introspection.Aliases
  alias AshCredo.Introspection.Block
  alias AshCredo.Introspection.LexicalScopeWalker
  alias AshCredo.Orchestration
  alias Credo.Code.Name

  # Keyed on the module resolved through the lexical environment, so
  # aliased forms (`alias DateTime, as: DT`) match too. Each value holds
  # the builtin that replaces the bare call and the builtins that replace
  # an offset from it. `Time.utc_now` maps to `nil`: Ash has no expression
  # builtin that returns the current time of day, so the message advises
  # passing the value in instead of naming a replacement.
  @time_calls %{
    {Date, :utc_today} => {"today()", "`date_add(today(), -7, :day)`"},
    {DateTime, :utc_now} => {"now()", "`ago(7, :day)` or `from_now(7, :day)`"},
    {NaiveDateTime, :utc_now} => {"now()", "`ago(7, :day)` or `from_now(7, :day)`"},
    {Time, :utc_now} => nil
  }

  @impl true
  def run(%SourceFile{} = source_file, params) do
    Orchestration.flat_map_resource_or_fragment_context(source_file, params, fn context,
                                                                                issue_meta ->
      envs = expr_envs(context)

      context.module_ast
      |> Block.module_body()
      |> Enum.reject(&match?({:defmodule, _, _}, &1))
      |> Enum.flat_map(&expr_issues(&1, envs, issue_meta))
    end)
  end

  # Maps each `expr(...)` node in the module to the `Macro.Env` visible at
  # it, so pinned calls resolve through the directives lexically in scope.
  # Keyed on the node itself: its meta carries line/column, so structural
  # equality identifies the call site.
  defp expr_envs(context) do
    {envs, _scope} =
      LexicalScopeWalker.traverse(
        context.module_ast,
        %{},
        fn
          {:expr, _, [_body]} = node, scope, acc ->
            Map.put_new(acc, node, LexicalScopeWalker.env(scope))

          _node, _scope, acc ->
            acc
        end,
        fn _node, _scope, acc -> acc end,
        env: context.env
      )

    envs
  end

  # Walks the whole `expr` body, nested `expr` calls included, so the
  # outer walk must not enter it again.
  defp expr_issues(ast, envs, issue_meta) do
    prewalk_compile_time(ast, fn
      {:expr, _meta, [body]} = node, acc ->
        {:pruned, pinned_issues(body, Map.fetch!(envs, node), issue_meta) ++ acc}

      node, acc ->
        {node, acc}
    end)
  end

  defp pinned_issues(body, env, issue_meta) do
    Credo.Code.prewalk(
      body,
      fn
        {:^, meta, [pinned]}, acc ->
          {:pruned, frozen_issues(pinned, meta, env, issue_meta) ++ acc}

        node, acc ->
          {node, acc}
      end,
      []
    )
  end

  # The pinned value is itself the time call, or an expression that
  # evaluates one somewhere inside.
  defp frozen_issues(pinned, pin_meta, env, issue_meta) do
    case time_call(pinned, env) do
      {:ok, called, replacement} ->
        trigger = "^#{called}()"
        [frozen_issue(direct_message(replacement, trigger), trigger, pin_meta, issue_meta)]

      :error ->
        prewalk_compile_time(pinned, &nested_issue(&1, &2, env, issue_meta))
    end
  end

  defp nested_issue(node, acc, env, issue_meta) do
    case time_call(node, env) do
      {:ok, called, replacement} ->
        {_function, meta, _args} = node
        message = nested_message(replacement, called)
        {node, [frozen_issue(message, called, meta, issue_meta) | acc]}

      :error ->
        {node, acc}
    end
  end

  # Resolves the call's target module through the env visible at the
  # enclosing `expr`, so an aliased `DT.utc_now()` matches and an
  # unrelated module's `utc_now` does not.
  defp time_call({{:., _, [{:__aliases__, _, segments}, func]}, _, args}, env)
       when is_list(args) do
    with {:ok, module} <- Aliases.expand_to_module(segments, env),
         {:ok, replacement} <- Map.fetch(@time_calls, {module, func}) do
      {:ok, "#{Name.full(segments)}.#{func}", replacement}
    end
  end

  defp time_call(_node, _env), do: :error

  defp frozen_issue(message, trigger, meta, issue_meta),
    do: format_issue(issue_meta, message: message, trigger: trigger, line_no: meta[:line])

  defp direct_message(nil, pinned) do
    "`#{pinned}` is evaluated at compile time and never updates, and no " <>
      "expression builtin returns the current time of day. Pass the value " <>
      "as an action argument, or compare datetimes with `now()`."
  end

  defp direct_message({replacement, _offset}, pinned) do
    "Use `#{replacement}` instead of `#{pinned}` in Ash expressions. " <>
      "The pinned call is evaluated at compile time and never updates."
  end

  defp nested_message(replacement, called) do
    "`#{called}()` inside a pinned value is evaluated at compile time and never updates. " <>
      nested_advice(replacement)
  end

  defp nested_advice(nil), do: "Pass the value as an action argument."

  defp nested_advice({replacement, offset}) do
    "Compute the value in the expression from `#{replacement}`, or with an offset " <>
      "such as #{offset}, or pass it as an action argument."
  end

  # Heads whose bodies run after compilation: the pinned call inside them
  # is re-evaluated per invocation, so the freeze bug does not exist
  # there.
  @deferred_heads ~w(def defp defmacro defmacrop fn &)a

  # Prewalks the code that runs while the DSL compiles.
  defp prewalk_compile_time(ast, fun) do
    Credo.Code.prewalk(
      ast,
      fn
        # An immediately-invoked fn/capture runs while the DSL compiles, so
        # its body is NOT deferred: unwrap it and keep walking the bodies.
        # The call arguments evaluate at the call site too, so walk them
        # as well (`(fn e -> e end).(expr(^DateTime.utc_now()))`).
        {{:., _, [{:fn, _, clauses}]}, _meta, args}, acc when is_list(args) ->
          {{:__block__, [], [clause_bodies(clauses) | args]}, acc}

        {{:., _, [{:&, _, capture_body}]}, _meta, args}, acc when is_list(args) ->
          {{:__block__, [], List.wrap(capture_body) ++ args}, acc}

        {head, _meta, args}, acc when head in @deferred_heads and is_list(args) ->
          {:pruned, acc}

        node, acc ->
          fun.(node, acc)
      end,
      []
    )
  end

  defp clause_bodies(clauses) when is_list(clauses) do
    {:__block__, [],
     Enum.map(clauses, fn
       {:->, _, [_args, body]} -> body
       other -> other
     end)}
  end

  defp clause_bodies(other), do: other
end
