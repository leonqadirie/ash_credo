defmodule AshCredo.Check.Warning.ActionWithoutPolicy do
  use AshCredo.CompiledCheck,
    base_priority: :high,
    category: :warning,
    tags: [:ash, :security],
    explanations: [
      check: """
      Flags an action that no policy of its resource can apply to.

          policies do
            policy action_type(:read) do
              authorize_if always()
            end
          end

          actions do
            defaults [:read]

            create :register do
              # ^^^^^^^^ - no policy has a condition that matches
            end
          end

      A resource with `Ash.Policy.Authorizer` forbids every action that
      falls under no policy. Ash compiles such an action without an error
      or a warning, and the caller only learns about it from a `Forbidden`
      error at runtime.

      The check reads the resolved policies and actions from the compiled
      resource, together with the policies of the resource's domain. It
      evaluates the conditions it can decide from the action alone:
      `action/1`, `action_type/1`, `resource/1`, `always/0` and `never/0`.
      It treats every other condition, such as an expression or an actor
      check, as one that can match. A policy applies to an action when none
      of its conditions rules the action out. A `bypass` counts like a
      policy, and a policy inside a `policy_group` also has to pass the
      group's condition.

      The check reports an action declared in the resource's own file on
      its line. It reports every other action, such as one that `defaults`
      or an extension defines, on the resource's `use Ash.Resource` line.

      The check skips a resource without `Ash.Policy.Authorizer` and a
      resource without any policy.

      An action that only ever runs with `authorize?: false` needs no
      policy. Disable the check on the line of such an action.

      ## Requirements

      Compile your project before running `mix credo`. If Ash is not
      available in the VM running Credo, the check is a no-op and emits a
      single diagnostic.
      """
    ]

  alias AshCredo.Introspection.Compiled, as: CompiledIntrospection
  alias AshCredo.Introspection.CompiledResource
  alias AshCredo.Orchestration

  @impl AshCredo.CompiledCheck
  def run_compiled(source_file, params) do
    own_file = Path.expand(source_file.filename)

    Orchestration.flat_map_named_resource(source_file, params, fn resource, context, issue_meta ->
      resource
      |> CompiledIntrospection.inspect_module()
      |> Orchestration.with_resource_info(resource, context, issue_meta, __MODULE__, fn info ->
        resource
        |> unmatched_actions(info)
        |> Enum.map(&issue(&1, resource, context, issue_meta, own_file))
      end)
    end)
  end

  # `Ash.Policy.Authorizer` and the check modules below are bare atom
  # literals, so this file compiles in a project without Ash.
  defp unmatched_actions(
         resource,
         %CompiledResource{authorizers: authorizers, policies: policies} = info
       ) do
    with true <- Ash.Policy.Authorizer in authorizers,
         [_ | _] = all <- CompiledIntrospection.domain_policies(info.domain) ++ policies do
      Enum.reject(info.actions, fn action ->
        Enum.any?(all, &applies?(&1, action, resource))
      end)
    else
      _ -> []
    end
  end

  defp applies?(%{condition: condition}, action, resource) do
    condition
    |> List.wrap()
    |> Enum.all?(&(verdict(&1, action, resource) != false))
  end

  # Returns whether the condition matches the action, or `:unknown` for a
  # condition that depends on more than the action and the resource. Ash
  # builds the options of its built-in checks as keyword lists.
  defp verdict({Ash.Policy.Check.Action, opts}, action, _resource),
    do: member(opts[:action], action.name)

  defp verdict({Ash.Policy.Check.ActionType, opts}, action, _resource),
    do: member(opts[:type], action.type)

  defp verdict({Ash.Policy.Check.Resource, opts}, _action, resource),
    do: member(opts[:resource], resource)

  defp verdict({Ash.Policy.Check.Static, opts}, _action, _resource), do: opts[:result]

  defp verdict(_condition, _action, _resource), do: :unknown

  defp member(values, value) when is_list(values), do: value in values
  defp member(_values, _value), do: :unknown

  defp issue(action, resource, context, issue_meta, own_file) do
    name = inspect(action.name)

    case CompiledIntrospection.entity_location(action) do
      {file, line} when file == own_file ->
        format_issue(issue_meta,
          message: "Action `#{name}` #{consequence(resource)}",
          trigger: name,
          line_no: line
        )

      elsewhere ->
        format_issue(issue_meta,
          message: "Action `#{name}`, #{origin(elsewhere)}, #{consequence(resource)}",
          line_no: context.use_line || 1
        )
    end
  end

  defp consequence(resource) do
    "matches the condition of no policy of `#{inspect(resource)}`, so Ash forbids it " <>
      "for every actor. Add a policy whose condition covers the action."
  end

  defp origin(nil), do: "defined by `defaults` or an extension"
  defp origin({file, line}), do: "declared in `#{Path.relative_to_cwd(file)}:#{line}`"
end
