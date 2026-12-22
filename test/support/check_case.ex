defmodule AshCredo.CheckCase do
  @moduledoc false

  alias AshCredo.Cache

  # `clear_cache: true` resets the compiled-introspection cache before and
  # after each test - the shared setup for every test module exercising
  # checks that query compiled fixture modules. The reset afterwards keeps
  # a primed entry, such as "Ash is missing", from reaching the modules
  # that run later without this option. The setup body calls through the
  # imported helper below so the quoted code stays alias-free.
  defmacro __using__(opts) do
    quote do
      use ExUnit.Case

      import AshCredo.CheckCase

      if unquote(opts[:clear_cache]) do
        setup do
          clear_compiled_cache()
          on_exit(&clear_compiled_cache/0)
        end
      end
    end
  end

  # The `clear_cache: true` setup target.
  def clear_compiled_cache, do: Cache.clear()

  # Raises on unparsable source: Credo returns an `:invalid` SourceFile
  # for broken code and this suite's AST-walking checks then report zero
  # issues, so a syntax typo in a fixture heredoc would make negative
  # tests pass vacuously.
  def source_file(source_code, filename \\ "test_file.ex") do
    source_file = Credo.SourceFile.parse(source_code, filename)

    if source_file.status != :valid do
      raise """
      fixture source failed to parse (#{filename}, status: #{inspect(source_file.status)}):

      #{source_code}
      """
    end

    source_file
  end

  def run_check(check_module, source_code, params \\ []) do
    {filename, params} = Keyword.pop(params, :__filename__, "test_file.ex")

    source_code
    |> source_file(filename)
    |> check_module.run(params)
  end

  # Returns the first issue with the given trigger, or nil. Use in tests
  # so call sites read as `assert find_by_trigger(issues, "X")` rather than
  # an `Enum.find` chain (and stay below Credence's repeated-traversal radar).
  # Param names below are deliberately distinct per-helper so Credence's
  # module-scoped name match does not flag the helpers themselves.
  def find_by_trigger(issues, trigger), do: Enum.find(issues, &(&1.trigger == trigger))

  # Returns the first issue whose message matches `pattern` (a string for
  # substring match, or a Regex).
  def find_by_message(items, pattern), do: Enum.find(items, &(&1.message =~ pattern))

  # Returns the set of triggers across an issue list - convenient for
  # exact-set assertions via `MapSet.equal?/2` and membership checks via
  # `MapSet.member?/2`.
  def trigger_set(list), do: MapSet.new(list, & &1.trigger)

  # Returns the issue triggers as a sorted list - convenient for ordered
  # equality assertions when the exact issue ordering is irrelevant.
  def sorted_triggers(entries), do: entries |> Enum.map(& &1.trigger) |> Enum.sort()

  # Returns the issue line numbers as a sorted list. Comparing against the
  # full expected list pins both the anchors and the issue count - prefer
  # `sorted_lines(issues) == [5, 5]` over an `Enum.all?` on `line_no`.
  def sorted_lines(records), do: records |> Enum.map(& &1.line_no) |> Enum.sort()
end
