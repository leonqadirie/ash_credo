defmodule AshCredo.Check.Warning.UnknownAction do
  use AshCredo.CompiledCheck,
    base_priority: :high,
    category: :warning,
    tags: [:ash],
    explanations: [
      check: """
      Flags raw `Ash.*` API calls that reference an action that does not
      exist on the resolved resource. Catches typos at lint time:

          Ash.read!(MyApp.Post, action: :publishd)
          #                             ^^^^^^^^ - no such action
          # Did you mean `:published`?

      The check uses Ash's runtime introspection
      (`Ash.Resource.Info.actions/1`) to read the resource's fully
      resolved action list, then jaro distance to suggest the closest
      known action name when one is similar enough.

      Unlike `Refactor.UseCodeInterface`, this check is objective: the
      action either exists on the resource or it doesn't. There's nothing
      to configure.

      The check covers `Ash.read`/`get`/`read_one`/`read_first`/`stream!`,
      `Ash.create`/`update`/`destroy` with an `action:` option,
      `Ash.bulk_*`, `Ash.Changeset.for_*`, `Ash.Query.for_read` and
      `Ash.ActionInput.for_action`. The action must be a literal atom, and
      the resource a literal module or the visible origin of a query or
      record, such as `post = Ash.get!(MyApp.Post, id)`. Aggregates such
      as `Ash.count` are not covered.

      ## Requirements

      Your project must be compiled before running `mix credo`. If Ash is
      not available in the VM running Credo, the check is a no-op and
      emits a single diagnostic.
      """
    ]

  alias AshCredo.Introspection.{AshCallResolver, AshCallSite}
  alias AshCredo.Introspection.Compiled, as: CompiledIntrospection
  alias AshCredo.NameHint

  @impl AshCredo.CompiledCheck
  def run_compiled(source_file, params) do
    issue_meta = IssueMeta.for(source_file, params)

    source_file
    |> AshCallResolver.sites()
    |> Enum.flat_map(&check_site(&1, issue_meta))
  end

  defp check_site(%AshCallSite{resolution: {:ok, resource, info}} = site, issue_meta) do
    case CompiledIntrospection.action(resource, site.action_name) do
      {:error, :unknown_action} ->
        [unknown_action_issue(resource, info.actions, site, issue_meta)]

      _ ->
        []
    end
  end

  # `:not_loadable` resources are reported by `UseCodeInterface` (gated on
  # its `enforce_code_interface_outside_domain` flag); emitting a second
  # "could not load" diagnostic from here would just double the noise.
  defp check_site(%AshCallSite{}, _issue_meta), do: []

  defp unknown_action_issue(resource, known_actions, site, issue_meta) do
    qualified = AshCallResolver.qualified_call(site)
    hint = NameHint.did_you_mean(Enum.map(known_actions, & &1.name), site.action_name)

    format_issue(issue_meta,
      message:
        "Unknown action `:#{site.action_name}` on `#{inspect(resource)}` (called via `#{qualified}/#{site.arity}`).#{hint}",
      trigger: qualified,
      line_no: site.call_meta[:line]
    )
  end
end
