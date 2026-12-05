defmodule AshCredo.Check.Warning.UnknownActionInPolicy do
  use AshCredo.CompiledCheck,
    base_priority: :high,
    category: :warning,
    tags: [:ash, :security],
    explanations: [
      check: """
      Flags a policy that names an action the resource does not define.

          policies do
            policy action([:read, :creat]) do
              #                   ^^^^^^ - no such action
              # Did you mean `:create`?
              authorize_if actor_present()
            end
          end

      Ash compiles a misspelt name without an error or a warning. The
      `action` check then never matches, so the policy never applies to
      the action the author meant. That action falls under no policy and
      Ash forbids it at runtime. A misspelt name in `forbid_if action(...)`
      has the opposite effect: the rule never forbids the action.

      The check reads the resolved `policies` and `field_policies` from the
      compiled resource and compares every `Ash.Policy.Check.Action`
      reference with the resource's actions. It covers the condition of a
      `policy`, `bypass`, `policy_group`, `field_policy` and
      `field_bypass`, and the `authorize_if`/`forbid_if`/... checks inside
      them.

      Reading the compiled resource lets the check see policies that
      `Spark.Dsl.Fragment` modules and extensions contribute. The check
      reports a policy written in the resource's own file on the line of
      the misspelt name. It reports every other policy on the resource's
      `use Ash.Resource` line and names the file that declares the policy.

      The check does not inspect domain-level policies: a domain policy
      applies to every resource in the domain, and each resource defines
      its own actions.

      ## Requirements

      Compile your project before running `mix credo`. If Ash is not
      available in the VM running Credo, the check is a no-op and emits a
      single diagnostic.
      """
    ]

  alias AshCredo.Introspection.Compiled, as: CompiledIntrospection
  alias AshCredo.NameHint
  alias AshCredo.Orchestration

  @impl AshCredo.CompiledCheck
  def run_compiled(source_file, params) do
    Orchestration.flat_map_named_resource(source_file, params, fn resource, context, issue_meta ->
      check_resource(resource, context, issue_meta, source_file)
    end)
  end

  defp check_resource(resource, context, issue_meta, source_file) do
    resource
    |> CompiledIntrospection.inspect_module()
    |> Orchestration.with_resource_info(resource, context, issue_meta, __MODULE__, fn info ->
      resource
      |> unknown_references(info.actions)
      |> issues(resource, info.actions, context, issue_meta, source_file)
    end)
  end

  # Returns one `{kind, name, anno}` per unknown action name, in
  # declaration order. `anno` is the Spark source annotation of the
  # entity that carries the name, or `nil` when Spark recorded none.
  defp unknown_references(resource, actions) do
    known = MapSet.new(actions, & &1.name)

    case CompiledIntrospection.policy_entities(resource) do
      {:ok, %{policies: policies, field_policies: field_policies}} ->
        for {kind, entities} <- [policy: policies, field_policy: field_policies],
            {names, anno} <- Enum.flat_map(entities, &action_references/1),
            name <- Enum.uniq(names),
            not MapSet.member?(known, name),
            do: {kind, name, anno}

      {:error, _reason} ->
        []
    end
  end

  # A policy, policy group or field policy: its condition holds check
  # references, and its `policies` list holds checks or, for a group,
  # nested policies. The clause matches on the fields rather than on the
  # struct names, so it compiles in a project without Ash.
  defp action_references(%{condition: condition, policies: nested} = entity) do
    anno = anno(entity)

    condition_references =
      for reference <- List.wrap(condition),
          names = action_names(reference),
          do: {names, anno}

    condition_references ++ Enum.flat_map(List.wrap(nested), &action_references/1)
  end

  # An `authorize_if`/`forbid_if`/... check inside a policy.
  defp action_references(%{check_module: module, check_opts: opts} = check) do
    case action_names({module, opts}) do
      nil -> []
      names -> [{names, anno(check)}]
    end
  end

  defp action_references(_other), do: []

  # Returns the action names of an `Ash.Policy.Check.Action` reference, or
  # `nil` for every other reference and for an `:action` option that is
  # not a list of atoms.
  defp action_names({Ash.Policy.Check.Action, opts}) when is_list(opts) do
    with true <- Keyword.keyword?(opts),
         [_ | _] = names <- Keyword.get(opts, :action),
         true <- Enum.all?(names, &is_atom/1) do
      names
    else
      _ -> nil
    end
  end

  defp action_names(_reference), do: nil

  defp anno(%{__spark_metadata__: %{anno: anno}}), do: anno
  defp anno(_entity), do: nil

  defp issues([], _resource, _actions, _context, _issue_meta, _source_file), do: []

  defp issues(references, resource, actions, context, issue_meta, source_file) do
    own_file = Path.expand(source_file.filename)
    # The check parses the source only for a resource with findings.
    ast = literal_ast(source_file)

    Enum.map(references, fn {kind, name, anno} ->
      hint = NameHint.did_you_mean(Enum.map(actions, & &1.name), name)
      {file, line} = location(anno)

      if file == own_file do
        format_issue(issue_meta,
          message:
            "#{label(kind)} names action `#{inspect(name)}`, which `#{inspect(resource)}` " <>
              "does not define, so its `action` check never matches.#{hint}",
          trigger: inspect(name),
          line_no: literal_line(ast, line, name) || line
        )
      else
        format_issue(issue_meta,
          message:
            "#{label(kind)} #{origin(file, line)} names action `#{inspect(name)}`, which " <>
              "`#{inspect(resource)}` does not define, so its `action` check never matches.#{hint}",
          line_no: context.use_line || 1
        )
      end
    end)
  end

  defp label(:policy), do: "Policy"
  defp label(:field_policy), do: "Field policy"

  defp origin(nil, _line), do: "from a fragment or extension"
  defp origin(file, line), do: "declared in `#{Path.relative_to_cwd(file)}:#{line}`"

  # Returns the absolute file and the line of a Spark annotation, or
  # `{nil, nil}` when the annotation lacks either.
  defp location(nil), do: {nil, nil}

  defp location(anno) do
    file = :erl_anno.file(anno)
    line = :erl_anno.line(anno)

    if file != :undefined and is_integer(line) and line > 0 do
      {file |> to_string() |> Path.expand(), line}
    else
      {nil, nil}
    end
  end

  # Parses the source with every literal wrapped in a `:__block__` node,
  # because a bare atom carries no line metadata.
  defp literal_ast(source_file) do
    source_file
    |> Credo.SourceFile.source()
    |> Code.string_to_quoted(
      columns: true,
      literal_encoder: fn literal, meta -> {:ok, {:__block__, meta, [literal]}} end
    )
    |> case do
      {:ok, ast} -> ast
      {:error, _reason} -> nil
    end
  end

  # Returns the line of the literal `name` inside the first `action(...)`
  # call of the DSL entity that starts on `entity_line`, or `nil` when the
  # entity does not write the name as a literal there (a module attribute,
  # a variable, or a source file that changed since the last compile).
  defp literal_line(nil, _entity_line, _name), do: nil

  defp literal_line(ast, entity_line, name) do
    with {_call, _meta, _args} = entity <- find_node(ast, &starts_on?(&1, entity_line)),
         {:__block__, meta, [^name]} <- find_node(entity, &literal_in_action_call(&1, name)) do
      meta[:line]
    else
      _ -> nil
    end
  end

  defp starts_on?({call, meta, args}, line) when is_atom(call) and is_list(args),
    do: if(meta[:line] == line, do: {call, meta, args})

  defp starts_on?(_node, _line), do: nil

  defp literal_in_action_call({:action, _meta, [_ | _] = args}, name),
    do: find_node(args, &literal(&1, name))

  defp literal_in_action_call(_node, _name), do: nil

  defp literal({:__block__, _meta, [name]} = node, name), do: node
  defp literal(_node, _name), do: nil

  # Returns the first truthy result of `fun` over `ast` in pre-order, so
  # an enclosing node wins over the nodes it contains.
  defp find_node(ast, fun) do
    {_ast, found} =
      Macro.prewalk(ast, nil, fn
        node, nil -> {node, fun.(node)}
        node, found -> {node, found}
      end)

    found
  end
end
