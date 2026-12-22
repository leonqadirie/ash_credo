defmodule AshCredo.Introspection.AshCallScanner do
  @moduledoc """
  Lower layer of the Ash call pipeline: scans a source file's AST and
  yields every `Ash.*` call together with the lexical environment
  visible at that point - alias frames, binding frames, branch depth,
  pipe origins, and the enclosing module's segments.

  This module knows nothing about specific Ash API entry points. The
  semantic interpretation ("this call has a literal resource at arg 0
  and an action in the keyword opts, resolve it to a real module")
  lives one layer up in `AshCredo.Introspection.AshCallResolver`.

  Three output flavours of increasing richness:

    * `calls/1` - raw call ASTs
    * `calls_with_module/1` - `{ast, expanded_module_segments}` tuples
    * `calls_with_context/1` - `AshCredo.Introspection.AshCallContext`
      structs with the call AST, expanded module, pipe-normalized args,
      alias env, bindings, and enclosing module segments

  All three read one memoized scan per file, keyed on filename plus
  source hash, so the walk runs once per file per Credo run no matter
  how many checks consume it.
  """

  import AshCredo.Introspection.ModuleStack, only: [is_module_definition: 1]

  alias AshCredo.Cache
  alias AshCredo.Introspection
  alias AshCredo.Introspection.Aliases
  alias AshCredo.Introspection.AshCallContext
  alias AshCredo.Introspection.ModuleStack

  @calls_key_tag {__MODULE__, :calls}

  @scope_keys Aliases.scope_keys()
  @branch_scope_nodes ~w(if unless case cond with try receive for)a
  @function_scope_nodes ~w(def defp defmacro defmacrop)a
  @alias_scope_nodes Aliases.alias_scope_nodes()
  # Constructs that see the bindings around them and keep their own inside.
  # `case`, `if` and the like are absent: their subject binds for the code
  # that follows.
  @nested_binding_scope_nodes ~w(fn for with)a
  @binding_scope_nodes @nested_binding_scope_nodes ++ @function_scope_nodes
  # Every node that opens an alias, binding, or branch scope.
  @lexical_scope_nodes Enum.uniq(
                         @alias_scope_nodes ++ @binding_scope_nodes ++ @branch_scope_nodes
                       )

  @doc "Returns all `Ash.*` API call AST nodes, resolving aliases lexically."
  @spec calls(Credo.SourceFile.t()) :: [Macro.t()]
  def calls(source_file) do
    source_file |> calls_with_context() |> Enum.map(& &1.call_ast)
  end

  @doc "Returns `{call_ast, expanded_module_segments}` tuples for all `Ash.*` calls."
  @spec calls_with_module(Credo.SourceFile.t()) :: [{Macro.t(), [atom()]}]
  def calls_with_module(source_file) do
    source_file |> calls_with_context() |> Enum.map(&{&1.call_ast, &1.expanded_module})
  end

  @doc "Returns an `AshCredo.Introspection.AshCallContext` for every `Ash.*` call, in source order."
  @spec calls_with_context(Credo.SourceFile.t()) :: [AshCallContext.t()]
  def calls_with_context(source_file) do
    key = {@calls_key_tag, source_file.filename, Introspection.source_hash(source_file)}

    Cache.memoize(key, fn -> traverse(source_file) end)
  end

  defp traverse(source_file) do
    {_, %{calls: calls}} =
      source_file
      |> Credo.SourceFile.ast()
      |> Macro.traverse(
        initial_state(),
        &enter_node/2,
        &leave_node/2
      )

    Enum.reverse(calls)
  end

  # Module identity comes from `ModuleStack`, shared with
  # `LexicalScopeWalker`: a definition's module is current only inside
  # its own `do` body.
  defp enter_node({:do, _body} = ast, state) do
    state = update_in(state.module_stack, &ModuleStack.enter_do(&1, ast))
    {ast, push_alias_frame(state)}
  end

  defp enter_node({scope_key, _body} = ast, state) when scope_key in @scope_keys do
    {ast, push_alias_frame(state)}
  end

  defp enter_node({:->, meta, [args, _body]} = ast, state) do
    state = state |> push_alias_frame() |> push_binding_frame()
    condition? = MapSet.member?(state.condition_clauses, call_key(meta))
    {ast, if(condition?, do: state, else: forget_bindings(state, args))}
  end

  # The left side of a `cond` clause is an expression, not a pattern. The
  # clauses are remembered in the state, not marked in the AST, because
  # `ModuleStack` compares nodes to find the end of a module.
  defp enter_node({:cond, _, [[do: clauses]]} = ast, state) when is_list(clauses) do
    keys = for {:->, meta, _} <- clauses, into: state.condition_clauses, do: call_key(meta)
    {ast, enter_lexical_scope(%{state | condition_clauses: keys}, :cond)}
  end

  defp enter_node({kind, _, _} = ast, state) when is_module_definition(kind) do
    {stack, _segments} =
      ModuleStack.enter_definition(state.module_stack, ast, current_env(state))

    {ast, %{state | module_stack: stack}}
  end

  defp enter_node({node_name, _, _} = ast, state) when node_name in @lexical_scope_nodes do
    {ast, enter_lexical_scope(state, node_name)}
  end

  # `require ..., as:` sets up an alias too; `apply_directive/3` records
  # exactly the shapes that create one. Unlike the walker, the scanner
  # has no quote tracking: directives inside `quote do ... end` are
  # recorded, preserving long-standing scanner behavior.
  defp enter_node({directive, _, _} = ast, state) when directive in [:alias, :require] do
    {ast, capture_directive(state, ast)}
  end

  defp enter_node({:|>, _, [left, {{:., _, _}, meta, _}]} = ast, state) when is_list(meta) do
    {ast, track_pipe_origin(state, meta, left)}
  end

  defp enter_node({{:., _, [module_ast, _fun_name]}, _meta, args} = call_ast, state)
       when is_list(args) do
    expanded_module = expanded_call_module(module_ast, current_env(state))

    if match?([:Ash | _], expanded_module) do
      {call_ast, record_call(state, call_ast, expanded_module)}
    else
      {call_ast, state}
    end
  end

  defp enter_node(ast, state), do: {ast, state}

  defp leave_node({:do, _body} = ast, state) do
    state = pop_alias_frame(state)
    {ast, update_in(state.module_stack, &ModuleStack.leave_do(&1, ast))}
  end

  defp leave_node({scope_key, _body} = ast, state) when scope_key in @scope_keys do
    {ast, pop_alias_frame(state)}
  end

  defp leave_node({:->, _, [_args, _body]} = ast, state) do
    {ast, state |> pop_binding_frame() |> pop_alias_frame()}
  end

  defp leave_node({:=, _, [lhs, rhs]} = ast, state) do
    {ast, bind(state, lhs, rhs)}
  end

  defp leave_node({:<-, _, [pattern, _source]} = ast, state) do
    {ast, forget_bindings(state, pattern)}
  end

  # A defmodule or defprotocol aliases its (first literal) name in the
  # enclosing scope for the rest of that body, so the alias is registered
  # after the body's frame is gone and the parent frame is current again.
  defp leave_node({kind, _, _} = ast, state) when is_module_definition(kind) do
    {stack, child_absolute} = ModuleStack.leave_definition(state.module_stack)

    {ast, register_defmodule_alias(%{state | module_stack: stack}, ast, child_absolute)}
  end

  defp leave_node({node_name, _, _} = ast, state) when node_name in @lexical_scope_nodes do
    {ast, leave_lexical_scope(state, node_name)}
  end

  defp leave_node(ast, state), do: {ast, state}

  defp initial_state do
    %{
      env_frames: [Aliases.base_env()],
      binding_frames: [],
      branch_depth: 0,
      calls: [],
      pipe_origins: %{},
      condition_clauses: MapSet.new(),
      module_stack: %ModuleStack{}
    }
  end

  defp record_call(state, call_ast, expanded_module) do
    %{state | calls: [build_call_context(call_ast, expanded_module, state) | state.calls]}
  end

  defp build_call_context(
         {{:., _, [_module_ast, _fun_name]}, call_meta, args} = call_ast,
         expanded_module,
         state
       )
       when is_list(args) do
    %AshCallContext{
      call_ast: call_ast,
      expanded_module: expanded_module,
      args: normalized_call_args(args, call_meta, state.pipe_origins),
      env: current_env(state),
      bindings: current_bindings(state),
      enclosing_module_segments: current_module_segments(state)
    }
  end

  defp current_module_segments(state), do: ModuleStack.current(state.module_stack)

  defp enter_lexical_scope(state, node_name) do
    state
    |> maybe_push_alias_frame(node_name)
    |> maybe_push_binding_frame(node_name)
    |> maybe_enter_branch_scope(node_name)
  end

  defp leave_lexical_scope(state, node_name) do
    state
    |> maybe_leave_branch_scope(node_name)
    |> maybe_pop_binding_frame(node_name)
    |> maybe_pop_alias_frame(node_name)
  end

  defp maybe_push_alias_frame(state, node_name) when node_name in @alias_scope_nodes,
    do: push_alias_frame(state)

  defp maybe_push_alias_frame(state, _node_name), do: state

  defp maybe_pop_alias_frame(state, node_name) when node_name in @alias_scope_nodes,
    do: pop_alias_frame(state)

  defp maybe_pop_alias_frame(state, _node_name), do: state

  defp track_pipe_origin(state, meta, left) do
    key = call_key(meta)
    %{state | pipe_origins: Map.put(state.pipe_origins, key, left)}
  end

  # A pushed frame starts as a copy of its parent env; the pop discards
  # the additions made inside the scope.
  defp push_alias_frame(state) do
    update_in(state.env_frames, &[current_env(state) | &1])
  end

  defp pop_alias_frame(%{env_frames: [_ | rest]} = state) when rest != [] do
    %{state | env_frames: rest}
  end

  defp pop_alias_frame(state), do: state

  defp capture_directive(%{env_frames: [head | rest]} = state, directive_ast) do
    updated = Aliases.apply_directive(head, directive_ast, current_module_segments(state))
    %{state | env_frames: [updated | rest]}
  end

  defp register_defmodule_alias(%{env_frames: [head | rest]} = state, ast, child_absolute) do
    updated = Aliases.define_defmodule_alias(head, ast, child_absolute)
    %{state | env_frames: [updated | rest]}
  end

  defp current_env(%{env_frames: [env | _]}), do: env

  defp normalized_call_args(args, call_meta, pipe_origins) do
    case Map.get(pipe_origins, call_key(call_meta)) do
      nil -> args
      piped_arg -> [piped_arg | args]
    end
  end

  defp call_key(meta), do: {meta[:line], meta[:column] || 0}

  defp expanded_call_module({:__aliases__, _, segments}, env) when is_list(segments) do
    Aliases.expand_alias(segments, env)
  end

  defp expanded_call_module(_module_ast, _env), do: []

  defp maybe_push_binding_frame(state, node_name) when node_name in @function_scope_nodes do
    update_in(state.binding_frames, &[%{} | &1])
  end

  defp maybe_push_binding_frame(state, node_name) when node_name in @nested_binding_scope_nodes,
    do: push_binding_frame(state)

  defp maybe_push_binding_frame(state, _node_name), do: state

  defp maybe_pop_binding_frame(state, node_name) when node_name in @binding_scope_nodes,
    do: pop_binding_frame(state)

  defp maybe_pop_binding_frame(state, _node_name), do: state

  defp push_binding_frame(state) do
    update_in(state.binding_frames, &[current_bindings(state) | &1])
  end

  defp pop_binding_frame(state), do: update_in(state.binding_frames, &tl/1)

  defp current_bindings(%{binding_frames: [bindings | _]}), do: bindings
  defp current_bindings(_state), do: %{}

  defp maybe_enter_branch_scope(state, node_name) when node_name in @branch_scope_nodes do
    update_in(state.branch_depth, &(&1 + 1))
  end

  defp maybe_enter_branch_scope(state, _node_name), do: state

  defp maybe_leave_branch_scope(state, node_name) when node_name in @branch_scope_nodes do
    update_in(state.branch_depth, &max(&1 - 1, 0))
  end

  defp maybe_leave_branch_scope(state, _node_name), do: state

  # A copy keeps the expression its source holds now, whatever the source is
  # bound to later. Names inside that expression are still looked up at the
  # call. `__MODULE__` has the shape of a variable but is a value.
  defp bind(%{branch_depth: 0} = state, lhs, {source, _, ctx})
       when is_atom(source) and is_atom(ctx) and source != :__MODULE__ do
    case current_bindings(state) do
      %{{^source, ^ctx} => value} -> bind(state, lhs, value)
      _ -> forget_bindings(state, lhs)
    end
  end

  # Only a plain `name = value` outside a branch says what the name holds.
  defp bind(%{branch_depth: 0} = state, {name, _, ctx}, rhs)
       when is_atom(name) and is_atom(ctx) do
    update_bindings(state, &Map.put(&1, {name, ctx}, rhs))
  end

  defp bind(state, lhs, _rhs), do: forget_bindings(state, lhs)

  # Any other pattern gives its names a value the scanner cannot follow, so
  # their earlier value must not be used for them any more.
  defp forget_bindings(state, pattern) do
    update_bindings(state, &Map.drop(&1, binding_keys(pattern)))
  end

  defp update_bindings(%{binding_frames: [bindings | rest]} = state, fun) do
    %{state | binding_frames: [fun.(bindings) | rest]}
  end

  defp update_bindings(state, _fun), do: state

  defp binding_keys({:^, _, [_pinned]}), do: []

  # A guard reads names without binding them.
  defp binding_keys({:when, _, args}), do: args |> Enum.drop(-1) |> binding_keys()

  defp binding_keys({name, _, ctx}) when is_atom(name) and is_atom(ctx), do: [{name, ctx}]
  defp binding_keys({_form, _, args}), do: binding_keys(args)
  defp binding_keys({left, right}), do: binding_keys([left, right])
  defp binding_keys(list) when is_list(list), do: Enum.flat_map(list, &binding_keys/1)
  defp binding_keys(_literal), do: []
end
