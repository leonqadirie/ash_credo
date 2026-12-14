defmodule AshCredo.Introspection.CompiledResource do
  @moduledoc """
  Introspection facts about a compiled Ash resource, read from its BEAM
  metadata. Produced (and cached per module) by
  `AshCredo.Introspection.Compiled.inspect_module/1` and carried on
  `AshCredo.Introspection.AshCallSite`'s `:resolution`.
  """

  @enforce_keys [
    :resource?,
    :embedded?,
    :domain,
    :interfaces,
    :calculation_interfaces,
    :actions,
    :attributes,
    :primary_key,
    :identities,
    :authorizers,
    :policies
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          resource?: boolean(),
          embedded?: boolean(),
          domain: module() | nil,
          interfaces: [struct()],
          calculation_interfaces: [struct()],
          actions: [struct()],
          attributes: [struct()],
          primary_key: [atom()],
          identities: [struct()],
          authorizers: [module()],
          policies: [struct()]
        }
end
