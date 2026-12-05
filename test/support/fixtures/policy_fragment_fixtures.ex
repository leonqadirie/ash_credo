defmodule AshCredoFixtures.Policies.SharedPolicies do
  @moduledoc """
  `UnknownActionInPolicy` fragment fixture. Its policy names `:archives`,
  an action that `AshCredoFixtures.Policies.FromFragment` does not
  define. The fragment lives in its own file so the resource's source
  file never contains the policy.
  """

  use Spark.Dsl.Fragment, of: Ash.Resource, authorizers: [Ash.Policy.Authorizer]

  policies do
    policy action(:archives) do
      authorize_if always()
    end
  end
end
