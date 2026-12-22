defmodule AshCredo.Introspection.AshCallContext do
  @moduledoc """
  An `Ash.*` call found in the source AST together with the lexical
  environment visible at that point. Produced by
  `AshCredo.Introspection.AshCallScanner.calls_with_context/1` and
  consumed by `AshCredo.Introspection.AshCallResolver` (which carries it
  on `AshCredo.Introspection.AshCallSite`'s `:call_info`) and by checks
  that inspect raw call shapes.

  Fields:

    * `:call_ast` - the call node as it appears in the source.
    * `:expanded_module` - alias-expanded segments of the called module.
    * `:args` - the call's arguments, with a piped-in subject prepended.
    * `:env` - the `Macro.Env` holding the aliases visible at the call.
    * `:bindings` - simple variable bindings in scope, keyed on
      `{name, context}` with the bound right-hand side AST as value. A copy
      (`other = post`) has the expression its source held at that point.
      Names inside an expression refer to the bindings at the call, even if
      they were bound again since. A variable bound any other way since, such
      as by a pattern, is absent.
    * `:enclosing_module_segments` - absolute segments of the enclosing
      module, or `nil` when unknown.
  """

  @enforce_keys [:call_ast, :expanded_module, :args, :env, :bindings, :enclosing_module_segments]
  defstruct [:call_ast, :expanded_module, :args, :env, :bindings, :enclosing_module_segments]

  @type t :: %__MODULE__{
          call_ast: Macro.t(),
          expanded_module: [atom()],
          args: [Macro.t()],
          env: Macro.Env.t(),
          bindings: %{optional({atom(), atom() | nil}) => Macro.t()},
          enclosing_module_segments: [atom()] | nil
        }
end
