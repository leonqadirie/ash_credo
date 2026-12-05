defmodule AshCredo.CompiledCheck do
  @moduledoc """
  Base for checks that introspect compiled Ash modules.

  `use AshCredo.CompiledCheck` injects `use Credo.Check`, passing every
  option through unchanged, plus a generated `run/2` that guards every
  invocation with the Ash-availability check. When Ash isn't loaded in
  the VM running Credo, the check emits a single informational
  diagnostic, once per run across all compiled checks, and runs no
  introspection. Otherwise the wrapper delegates to the check's
  `run_compiled/2` callback.

  This makes the wrapper structural rather than a convention. A compiled
  check cannot run introspection without the guard, so it can never
  raise or silently no-op when the host project isn't compiled, and
  there is no wrapper call to forget.

  Implement `run_compiled/2`. Optionally override `active?/2` to skip
  the check entirely before the guard runs; a skipped check produces no
  issues and no ash-missing diagnostic. Use `active?/2` for checks
  disabled by path filters or configuration, so a disabled check stays
  silent even when Ash is unavailable.
  """

  alias AshCredo.Cache
  alias AshCredo.Introspection.Compiled, as: CompiledIntrospection
  alias Credo.Check
  alias Credo.IssueMeta
  alias Credo.SourceFile

  @ash_missing_warned_key {__MODULE__, :ash_missing_warned}

  @doc """
  Runs the check body. Invoked only when `active?/2` returns `true` and
  Ash is available in the VM. Returns the list of issues.
  """
  @callback run_compiled(SourceFile.t(), keyword()) :: [Credo.Issue.t()]

  @doc """
  Whether the check should run for this file and params at all. When
  `false`, the check produces no issues and no ash-missing diagnostic.
  Defaults to `true`.
  """
  @callback active?(SourceFile.t(), keyword()) :: boolean()

  @optional_callbacks active?: 2

  defmacro __using__(opts) do
    quote do
      @behaviour AshCredo.CompiledCheck

      use Credo.Check, unquote(opts)

      @impl Credo.Check
      def run(%SourceFile{} = source_file, params),
        do: AshCredo.CompiledCheck.run_guarded(__MODULE__, source_file, params)

      @impl AshCredo.CompiledCheck
      def active?(_source_file, _params), do: true

      defoverridable active?: 2
    end
  end

  # Runs the check body when Ash is loaded. Otherwise emits the
  # ash-missing diagnostic the first time any compiled check asks in this
  # run, and nothing after that. The insert into the run-scoped cache is
  # atomic across concurrent Credo tasks.
  @doc false
  def run_guarded(check, %SourceFile{} = source_file, params) do
    cond do
      not check.active?(source_file, params) ->
        []

      CompiledIntrospection.ash_available?() ->
        check.run_compiled(source_file, params)

      Cache.insert_new(@ash_missing_warned_key) ->
        [ash_missing_issue(IssueMeta.for(source_file, params), check)]

      true ->
        []
    end
  end

  # The check's short name appears in the message; its category and
  # priority shape the issue.
  defp ash_missing_issue(issue_meta, check) do
    short_name = check |> Module.split() |> List.last()

    Check.format_issue(
      issue_meta,
      [
        message:
          "Ash is not loaded in the VM running Credo - `#{short_name}` is a no-op. " <>
            "Add `:ash` as a dependency, or disable this check in `.credo.exs`.",
        line_no: 1
      ],
      check
    )
  end
end
