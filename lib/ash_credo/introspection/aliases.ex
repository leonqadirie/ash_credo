defmodule AshCredo.Introspection.Aliases do
  @moduledoc false

  @directive_kinds ~w(alias require import)a
  @scope_keys ~w(do else after rescue catch)a
  @alias_scope_nodes [:with, :for, :\\]

  @doc """
  Returns the keyword block keys whose bodies each open their own alias
  scope. Every `->` clause opens one too.
  """
  def scope_keys, do: @scope_keys

  @doc """
  Returns the call forms that open an alias scope around the whole node.
  Elixir confines an alias declared in a `with` or `for` clause to the
  construct, and one declared in a default argument (`\\`) to that
  default expression, so neither the function body nor later defaults
  see it. An alias declared in a `case`/`if`/`unless`/`cond` subject
  leaks into the enclosing body instead.

  Elixir also hides a `with` clause alias from the `else` block. Neither
  `AshCallScanner` nor `LexicalScopeWalker` models that, so `else`
  resolves it like the `do` block.
  """
  def alias_scope_nodes, do: @alias_scope_nodes

  @doc """
  Returns a fresh `Macro.Env` for accumulating lexical directives.

  Built via `Code.env_for_eval/1`, so `Kernel` is pre-required as in any
  real compilation unit. The Kernel import tables are dropped: nothing
  resolves imports through the env, and the run-scoped cache would
  otherwise copy them for every cached call.
  """
  def base_env do
    # mutare:ignore[atom,string] nothing reads the file name
    %{Code.env_for_eval(file: "nofile") | functions: [], macros: []}
  end

  @doc """
  Applies an `alias`/`require`/`import` directive AST node to `env` and
  returns the updated env. Malformed or unresolvable directives leave
  the env unchanged (a graceful skip), matching how unparsable
  directives produced no alias entry before.

  `enclosing` is the absolute segment list of the innermost literal
  `defmodule`, or `nil` when unknown; it substitutes a leading
  `__MODULE__` in the directive target (`alias __MODULE__.Post`) at
  declaration time, which is where Elixir itself resolves it.

  `require Mod, as: Q` registers both the require and the alias.
  `import Mod` is registered via `Macro.Env.define_require/4` rather
  than `define_import/4`: consumers only ask whether a require holds at
  a point (import implies require in Elixir), and `define_import/4`
  raises for modules not loaded in the linting VM, which source-only
  references regularly are.
  """
  def apply_directive(%Macro.Env{} = env, directive_ast, enclosing) do
    directive_ast
    |> directive_targets()
    |> Enum.reduce(env, fn {kind, meta, target_segments, as_opts}, acc ->
      apply_target(acc, kind, meta, target_segments, as_opts, enclosing)
    end)
  end

  @doc """
  Resolves alias segments to a module atom through `env`, falling back
  to plain concatenation when no alias matches. Returns `:error` when
  the segments are not a non-empty list of plain atoms (e.g. they still
  carry an `unquote` or `__MODULE__` node).
  """
  def expand_to_module(segments, %Macro.Env{} = env) when is_list(segments) do
    if atom_segments?(segments) do
      case Macro.Env.expand_alias(env, [], segments) do
        {:alias, module} -> {:ok, module}
        :error -> {:ok, Module.concat(segments)}
      end
    else
      :error
    end
  end

  def expand_to_module(_segments, %Macro.Env{}), do: :error

  @doc """
  Extracts the alias segments from a `defmodule` or `defprotocol` AST node, or
  `nil` when the module name is not a literal alias (e.g.
  `Module.concat(...)`).
  """
  def defmodule_literal_segments({kind, _, [{:__aliases__, _, segs}, _]})
      when kind in [:defmodule, :defprotocol] and is_list(segs), do: segs

  def defmodule_literal_segments(_), do: nil

  @doc """
  Registers the alias a `defmodule` itself creates in the enclosing
  lexical scope: after `defmodule Post do ... end` inside `MyApp.Blog`,
  `Post` refers to `MyApp.Blog.Post` for the rest of the enclosing body.
  A dotted name aliases its first segment (`defmodule Blog.Article`
  inside `MyApp` makes `Blog` mean `MyApp.Blog`). Non-literal names and
  unknown absolute paths register nothing.
  """
  def define_defmodule_alias(%Macro.Env{} = env, defmodule_ast, child_absolute) do
    with literal when is_list(literal) <- defmodule_literal_segments(defmodule_ast),
         true <- atom_segments?(literal),
         true <- is_list(child_absolute) and atom_segments?(child_absolute),
         target when target != [] <- Enum.drop(child_absolute, -(length(literal) - 1)) do
      define(env, :alias, [], Module.concat(target), [])
    else
      _ -> env
    end
  end

  @doc """
  Resolves a literal `defmodule` name into absolute module segments
  through the visible env.

  When `parent_absolute` is empty, the module is top-level and the
  visible aliases apply to its literal segments. When it is a module
  path, the module is nested, and Elixir resolves it by prepending the
  enclosing path without applying lexical aliases to the nested name
  itself. An explicit `Elixir.*` name is absolute even inside a module
  whose name is unknown. Returned paths omit the `Elixir` root prefix.
  A leading `__MODULE__` is replaced with the parent's full path and
  the resulting name is absolute, without applying lexical aliases again.
  Returns `nil` when the segments are not a literal alias or a relative
  name's enclosing module path is already unknown.
  """
  def absolute_module_segments([{:__MODULE__, _, _} | _] = segments, parent, %Macro.Env{}) do
    case resolve_module_self(segments, parent) do
      {:ok, absolute} -> absolute
      :error -> nil
    end
  end

  def absolute_module_segments(literal_segments, parent_absolute, %Macro.Env{} = env)
      when is_list(literal_segments) do
    cond do
      not Enum.all?(literal_segments, &is_atom/1) -> nil
      match?([Elixir, _ | _], literal_segments) -> tl(literal_segments)
      is_nil(parent_absolute) -> nil
      parent_absolute == [] -> expand_alias(literal_segments, env)
      true -> parent_absolute ++ literal_segments
    end
  end

  def absolute_module_segments(_literal_segments, _parent_absolute, %Macro.Env{}), do: nil

  @doc """
  Expands module alias segments through `env` using the compiler's own
  resolution (`Macro.Env.expand_alias/4`). Segments in, segments out:
  unresolvable input (non-atom segments, no matching alias) is returned
  unchanged.
  """
  def expand_alias(segments, %Macro.Env{} = env) when is_list(segments) do
    with true <- atom_segments?(segments),
         {:alias, module} <- Macro.Env.expand_alias(env, [], segments),
         resolved when is_list(resolved) <- elixir_module_segments(module) do
      resolved
    else
      _ -> segments
    end
  end

  @doc """
  Substitutes `__MODULE__` elements in expanded alias segments with the
  enclosing `defmodule`'s absolute segments (`alias __MODULE__.Post`
  targets carry the raw `__MODULE__` AST tuple). Returns
  `{:ok, segments}` only when every resulting segment is an atom,
  because `Module.concat/1` raises on anything else, and `:error` when
  substitution is impossible (no enclosing literal module) or non-atom
  segments remain.
  """
  def resolve_module_self(segments, enclosing) when is_list(segments) do
    resolved =
      Enum.flat_map(segments, fn
        {:__MODULE__, _, _} when is_list(enclosing) and enclosing != [] -> enclosing
        other -> [other]
      end)

    if Enum.all?(resolved, &is_atom/1), do: {:ok, resolved}, else: :error
  end

  @doc """
  Resolves a module reference's alias segments: expands them through
  `env`, substitutes `__MODULE__` with `enclosing`, and drops a leading
  `Elixir` root so references match `absolute_module_segments/3`.
  Returns `:error` when the reference cannot be resolved without
  evaluating source code.
  """
  def resolve_alias(segments, %Macro.Env{} = env, enclosing) when is_list(segments) do
    segments
    |> expand_alias(env)
    |> resolve_module_self(enclosing)
    |> case do
      {:ok, [Elixir, _ | _] = resolved} -> {:ok, tl(resolved)}
      result -> result
    end
  end

  def resolve_alias(_segments, %Macro.Env{}, _enclosing), do: :error

  @doc """
  Resolves a module reference (an `__aliases__` node or bare segments)
  through a context map carrying `:env`. Non-reference input is returned
  unchanged.
  """
  def resolved_module_ref({:__aliases__, _meta, segments}, context) do
    resolved_module_ref(segments, context)
  end

  def resolved_module_ref(segments, %{env: %Macro.Env{} = env}) when is_list(segments) do
    expand_alias(segments, env)
  end

  def resolved_module_ref(other, _context), do: other

  # ── Macro.Env directive machinery ──

  # Normalizes a directive AST node into `{kind, meta, target_segments,
  # as_opts}` tuples. Grouped forms (`alias P.{A, B}`) yield one tuple per
  # suffix; `require`/`import` share the same shapes. Anything else yields
  # no tuples. `as_opts` is `[]`, `[as: Module]`, or the `:invalid` marker
  # for a multi-segment `as:` (invalid Elixir), in which case the whole
  # entry is skipped rather than misregistered under a guessed name.
  defp directive_targets({kind, meta, [target]}) when kind in @directive_kinds do
    directive_targets({kind, meta, [target, []]})
  end

  defp directive_targets({kind, meta, [{:__aliases__, _, segments}, opts]})
       when kind in @directive_kinds and is_list(opts) do
    [{kind, meta, segments, as_option(opts)}]
  end

  defp directive_targets({kind, meta, [{{:., _, [prefix, :{}]}, _, suffixes}, opts]})
       when kind in @directive_kinds and is_list(suffixes) and is_list(opts) do
    case grouped_prefix_segments(prefix) do
      nil ->
        []

      prefix_segments ->
        for {:__aliases__, _, suffix_segments} <- suffixes do
          {kind, meta, prefix_segments ++ suffix_segments, []}
        end
    end
  end

  defp directive_targets(_), do: []

  defp grouped_prefix_segments({:__aliases__, _, prefix_segments}), do: prefix_segments
  defp grouped_prefix_segments({:__MODULE__, _, _} = self_ref), do: [self_ref]
  defp grouped_prefix_segments(_), do: nil

  defp as_option(opts) do
    case Keyword.get(opts, :as) do
      nil ->
        []

      {:__aliases__, _, [name]} when is_atom(name) and not is_nil(name) ->
        [as: Module.concat([name])]

      {:__aliases__, _, _} ->
        :invalid

      _other ->
        []
    end
  end

  defp apply_target(env, _kind, _meta, _segments, :invalid, _enclosing), do: env

  defp apply_target(env, kind, meta, segments, as_opts, enclosing) do
    with {:ok, substituted} <- substitute_self(segments, enclosing),
         {:ok, module} <- expand_to_module(substituted, env) do
      define(env, kind, meta, module, as_opts)
    else
      _ -> env
    end
  end

  defp substitute_self([{:__MODULE__, _, _} | rest], enclosing)
       when is_list(enclosing) and enclosing != [] do
    {:ok, enclosing ++ rest}
  end

  defp substitute_self([{:__MODULE__, _, _} | _rest], _enclosing), do: :error
  defp substitute_self(segments, _enclosing), do: {:ok, segments}

  defp define(env, :alias, meta, module, as_opts) do
    keep_on_error(env, Macro.Env.define_alias(env, meta, module, as_opts ++ [trace: false]))
  end

  defp define(env, kind, meta, module, as_opts) when kind in [:require, :import] do
    keep_on_error(env, Macro.Env.define_require(env, meta, module, as_opts ++ [trace: false]))
  end

  defp keep_on_error(_env, {:ok, updated}), do: updated
  defp keep_on_error(env, {:error, _}), do: env

  defp atom_segments?(segments) do
    segments != [] and Enum.all?(segments, &(is_atom(&1) and not is_nil(&1)))
  end

  @doc """
  Splits an Elixir module atom into segment atoms (`MyApp.Post` becomes
  `[:MyApp, :Post]`). Returns `nil` for atoms outside the `Elixir.`
  namespace, where `Module.split/1` would raise.
  """
  def elixir_module_segments(module) when is_atom(module) do
    case Atom.to_string(module) do
      "Elixir." <> _rest -> module |> Module.split() |> Enum.map(&String.to_atom/1)
      _other -> nil
    end
  end
end
