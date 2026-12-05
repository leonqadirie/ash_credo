defmodule AshCredoFixtures.Authorizers.MoreResources do
  @moduledoc """
  `MissingAuthorizer` fragment fixture. It registers
  `AshCredoFixtures.Authorizers.ViaFragment`, which declares no
  authorizer. The fragment lives in its own file so the domain's source
  file never contains the `resource` line.
  """

  use Spark.Dsl.Fragment, of: Ash.Domain

  resources do
    resource AshCredoFixtures.Authorizers.ViaFragment
  end
end
