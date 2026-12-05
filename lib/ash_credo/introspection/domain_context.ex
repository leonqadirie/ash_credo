defmodule AshCredo.Introspection.DomainContext do
  @moduledoc """
  Metadata for an Ash domain module discovered in a source file, for
  checks that resolve the domain to its compiled module and anchor
  issues at its `use Ash.Domain` call.

  `:absolute_segments` is the full enclosing path of the domain's
  `defmodule` name (e.g. `[:MyApp, :Blog]`), or `nil` when an enclosing
  module name is not a literal alias.
  """

  @enforce_keys [:use_line, :absolute_segments]
  defstruct [:use_line, :absolute_segments]

  @type t :: %__MODULE__{
          use_line: pos_integer() | nil,
          absolute_segments: [atom()] | nil
        }
end
