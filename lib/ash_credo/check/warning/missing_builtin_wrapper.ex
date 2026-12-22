defmodule AshCredo.Check.Warning.MissingBuiltinWrapper do
  use AshCredo.CompiledCheck,
    base_priority: :high,
    category: :warning,
    tags: [:ash],
    explanations: [
      check: """
      Builtin change, validation, preparation, and calculation functions
      like `set_attribute`, `present`, `build`, and `concat` must be
      wrapped in their DSL entity (`change`, `validate`, `prepare`,
      `calculate ...`) when you use them inside an action body, a
      `pipeline` body, or a global section (`changes`, `validations`,
      `preparations`, `calculations`).

      These builtins are plain functions that Ash imports into the DSL
      scope. Without the wrapper, the call returns a spec tuple that is
      silently discarded: the change, validation, or preparation never
      runs, and no error or warning is raised at compile time or runtime.

          # Bad - compiles but silently does nothing
          create :register do
            accept [:email]
            present(:email)
            set_attribute(:status, :draft)
          end

          # Good - wrapped in the matching keyword
          create :register do
            accept [:email]
            validate present(:email)
            change set_attribute(:status, :draft)
          end

      The check examines each builtin family only in the scopes that import
      it, so it never flags a bare call the compiler already rejects. The
      advice is position-aware for `set_context`, which exists as both a
      change and a preparation builtin: in a pipeline the advice is
      `change`, in a read or generic action it is `prepare`.

      The check reads the builtin names from Ash's `*.Builtins` modules at
      analysis time, so builtins added in newer Ash versions are covered
      automatically. Because some builtin names are common words
      (`present`, `compare`, `match`, `build`, `load`, `select`), a bare
      call to a same-named local helper inside an action body gets flagged
      too; silence such a call with `# credo:disable-for-next-line`.
      """
    ]

  alias AshCredo.Introspection
  alias AshCredo.Introspection.Compiled
  alias AshCredo.Orchestration

  # One entry per builtin family. We read the builtin NAMES at run time
  # from `:builtins_module` via `Compiled.functions/1`, so builtins added
  # in newer Ash versions are covered without editing this file. Everything
  # else is hand-tuned scoping: it decides where we flag a family, and
  # which family owns names shared by more than one (`set_context`):
  #
  #   * changes - not :read or :action: those actions import only the
  #     Preparation and Validation builtins. The one change builtin that
  #     compiles bare in a generic action is `set_context` (via its
  #     Preparation.Builtins twin), and the preparations family owns it
  #     there, because generic actions take `prepare`, not `change`. The
  #     `changes` global section imports Change.Builtins (and
  #     Validation.Builtins), so the changes family owns `set_context`
  #     there.
  #   * validations - includes :read: read actions import
  #     Ash.Resource.Validation.Builtins and accept `validate` entities. All
  #     three global sections import Validation.Builtins.
  #   * preparations - only :read and :action import
  #     Ash.Resource.Preparation.Builtins; among the global sections, only
  #     `preparations` does, so `set_context` is unambiguous there.
  #   * calculations - the `calculations` section imports
  #     Ash.Resource.Calculation.Builtins (just `concat`); the fix is a full
  #     `calculate` entity, which the usage_prefix reflects.
  #
  # `:pipeline` controls which names we flag in `pipeline` bodies. Those
  # bodies import the change/validation/preparation families at once, but
  # NOT the calculation builtins - a bare `concat` there is a compile
  # error. In pipelines the changes family owns the ambiguous
  # `set_context`, since pipelines accept `change` entities, so the
  # preparations family excludes it.
  @families [
    %{
      builtins_module: Ash.Resource.Change.Builtins,
      wrapper: "change",
      action_types: ~w(create update destroy)a,
      pipeline: :all,
      global_sections: [:changes]
    },
    %{
      builtins_module: Ash.Resource.Validation.Builtins,
      wrapper: "validate",
      action_types: ~w(create read update destroy action)a,
      pipeline: :all,
      global_sections: [:validations, :changes, :preparations]
    },
    %{
      builtins_module: Ash.Resource.Preparation.Builtins,
      wrapper: "prepare",
      action_types: ~w(read action)a,
      pipeline: {:except, ~w(set_context)a},
      global_sections: [:preparations]
    },
    %{
      builtins_module: Ash.Resource.Calculation.Builtins,
      wrapper: "calculate",
      action_types: [],
      pipeline: :none,
      global_sections: [:calculations],
      usage_prefix: "calculate :name, :type, "
    }
  ]

  @impl AshCredo.CompiledCheck
  def run_compiled(source_file, params) do
    Enum.flat_map(@families, fn family ->
      naked_builtin_issues(source_file, params, family_opts(family))
    end)
  end

  # Resolve the family's builtin names from Ash and assemble the keyword
  # opts that `naked_builtin_issues/3` expects.
  defp family_opts(family) do
    builtins = resolve_builtins(family.builtins_module)

    [
      builtins: builtins,
      wrapper: family.wrapper,
      action_types: family.action_types,
      pipeline_builtins: pipeline_builtins(family.pipeline, builtins),
      global_sections: family.global_sections
    ] ++ usage_prefix_opt(family)
  end

  # Read the builtin function names live from the family's Ash module, so
  # new builtins are picked up automatically. The CompiledCheck guard
  # already skips the run when Ash is absent, so a non-loadable module
  # here means the installed Ash version lacks that family; the family
  # then doesn't flag.
  defp resolve_builtins(module) do
    case Compiled.functions(module) do
      {:ok, functions} -> functions |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
      {:error, :not_loadable} -> []
    end
  end

  defp pipeline_builtins(:all, builtins), do: builtins
  defp pipeline_builtins(:none, _builtins), do: []
  defp pipeline_builtins({:except, excluded}, builtins), do: builtins -- excluded

  defp usage_prefix_opt(%{usage_prefix: prefix}), do: [usage_prefix: prefix]
  defp usage_prefix_opt(_family), do: []

  # Flags bare calls to configured builtin functions at statement position
  # inside action bodies, `pipeline` bodies, and global sections,
  # suggesting the matching DSL wrapper keyword. The DSL scope imports
  # Ash's builtins as plain functions that return spec tuples, so an
  # unwrapped call is silently discarded and nothing warns at compile time
  # or runtime.
  #
  # Required `opts`:
  #
  #   * `:builtins` - the builtin function names to match
  #   * `:wrapper` - the DSL keyword to suggest (e.g. `"change"`)
  #   * `:action_types` - the action entity types to scan, limited to the
  #     actions whose scope actually imports the builtin family, so a bare
  #     call elsewhere is a compile error the compiler already catches
  #
  # Optional `opts`:
  #
  #   * `:pipeline_builtins` - builtin names to also flag at statement
  #     position inside `pipeline` bodies (defaults to `[]`). Pipeline
  #     bodies import all three builtin families at once, so for names that
  #     exist in more than one family, exactly one family owns each name to
  #     avoid double-flagging.
  #   * `:global_sections` - top-level DSL sections (e.g. `:validations`)
  #     whose direct entries we scan for bare builtin calls (defaults to
  #     `[]`).
  #   * `:usage_prefix` - the text to put before `builtin(...)` in the
  #     advice (defaults to `"<wrapper> "`).
  defp naked_builtin_issues(source_file, params, opts) do
    builtins = opts |> Keyword.fetch!(:builtins) |> MapSet.new()
    wrapper = Keyword.fetch!(opts, :wrapper)
    action_types = Keyword.fetch!(opts, :action_types)
    pipeline_builtins = opts |> Keyword.get(:pipeline_builtins, []) |> MapSet.new()
    global_sections = Keyword.get(opts, :global_sections, [])
    advice = {wrapper, Keyword.get(opts, :usage_prefix, "#{wrapper} ")}

    Orchestration.flat_map_resource_or_fragment_context(source_file, params, fn context,
                                                                                issue_meta ->
      action_issues =
        naked_builtin_section_issues(
          context,
          {:actions, action_types, builtins},
          advice,
          issue_meta
        )

      pipeline_issues =
        naked_builtin_section_issues(
          context,
          {:pipelines, [:pipeline], pipeline_builtins},
          advice,
          issue_meta
        )

      global_issues =
        Enum.flat_map(
          global_sections,
          &naked_global_section_issues(context, &1, builtins, advice, issue_meta)
        )

      action_issues ++ pipeline_issues ++ global_issues
    end)
  end

  defp naked_global_section_issues(context, section_name, builtins, advice, issue_meta) do
    context
    |> Introspection.resource_sections(section_name)
    |> Enum.flat_map(&naked_builtin_calls(&1, builtins, advice, issue_meta))
  end

  defp naked_builtin_section_issues(
         context,
         {section_name, entity_names, builtins},
         advice,
         issue_meta
       ) do
    if MapSet.size(builtins) > 0 do
      context
      |> Introspection.resource_sections(section_name)
      |> Introspection.action_entities(entity_names)
      |> Enum.flat_map(&naked_builtin_calls(&1, builtins, advice, issue_meta))
    else
      []
    end
  end

  # Works on any AST node with a do-block whose direct entries are
  # statements: action entities, pipeline entities, and global sections.
  defp naked_builtin_calls(ast, builtins, advice, issue_meta) do
    for {func_name, meta, _} <- Introspection.entity_body(ast),
        MapSet.member?(builtins, func_name) do
      naked_builtin_issue(func_name, advice, meta, issue_meta)
    end
  end

  defp naked_builtin_issue(func_name, {wrapper, usage_prefix}, meta, issue_meta) do
    format_issue(
      issue_meta,
      message:
        "`#{func_name}` has no effect without a `#{wrapper}` wrapper. " <>
          "Use `#{usage_prefix}#{func_name}(...)` instead.",
      trigger: "#{func_name}",
      line_no: meta[:line]
    )
  end
end
