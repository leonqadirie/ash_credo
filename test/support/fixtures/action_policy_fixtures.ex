defmodule AshCredoFixtures.ActionPolicies.Gaps do
  @moduledoc """
  `ActionWithoutPolicy` failure-path fixture. The policies cover `:read`,
  `:admin_only` and `:rename`. No policy can apply to `:destroy`,
  `:register`, `:archive` and `:ping`.

  The test reads this file as the check's source, so it finds each
  expected line by searching for the action's declaration.
  """

  use Ash.Resource,
    domain: AshCredoFixtures.Blog,
    validate_domain_inclusion?: false,
    authorizers: [Ash.Policy.Authorizer]

  policies do
    policy action_type(:read) do
      authorize_if always()
    end

    bypass action(:admin_only) do
      authorize_if actor_present()
    end

    policy [action_type(:create), action(:rename)] do
      authorize_if always()
    end

    policy_group action_type(:update) do
      policy action(:rename) do
        authorize_if always()
      end
    end

    policy never() do
      authorize_if always()
    end

    policy resource(AshCredoFixtures.ActionPolicies.Covered) do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy]

    create :register do
      accept [:title]
    end

    create :admin_only do
      accept [:title]
    end

    update :rename do
      accept [:title]
    end

    update :archive do
      accept []
    end

    action :ping, :string do
      run fn _input, _context -> {:ok, "pong"} end
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, public?: true
  end
end

defmodule AshCredoFixtures.ActionPolicies.Covered do
  @moduledoc """
  `ActionWithoutPolicy` success-path fixture. Each action falls under a
  policy: by name, by type, by this resource, through `always()`, or
  through a condition the check cannot decide.
  """

  use Ash.Resource,
    domain: AshCredoFixtures.Blog,
    validate_domain_inclusion?: false,
    authorizers: [Ash.Policy.Authorizer]

  policies do
    policy action([:read, :register]) do
      authorize_if always()
    end

    policy [action_type(:update), actor_present()] do
      authorize_if always()
    end

    policy [resource(__MODULE__), action_type(:destroy)] do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, update: []]

    create :register do
      accept [:title]
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, public?: true
  end
end

defmodule AshCredoFixtures.ActionPolicies.Undecidable do
  @moduledoc """
  `ActionWithoutPolicy` success-path fixture. The only policy has a
  condition that depends on the actor, so it can apply to every action.
  """

  use Ash.Resource,
    domain: AshCredoFixtures.Blog,
    validate_domain_inclusion?: false,
    authorizers: [Ash.Policy.Authorizer]

  policies do
    policy actor_present() do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: [], update: []]
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.ActionPolicies.NoPolicies do
  @moduledoc """
  `ActionWithoutPolicy` fixture with an authorizer and no policy, which
  `AuthorizerWithoutPolicies` reports.
  """

  use Ash.Resource,
    domain: AshCredoFixtures.Blog,
    validate_domain_inclusion?: false,
    authorizers: [Ash.Policy.Authorizer]

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.ActionPolicies.NoAuthorizer do
  @moduledoc "`ActionWithoutPolicy` fixture without an authorizer."

  use Ash.Resource,
    domain: AshCredoFixtures.Blog,
    validate_domain_inclusion?: false

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.ActionPolicies.UnderDomain do
  @moduledoc """
  `ActionWithoutPolicy` fixture whose domain contributes the only policy.
  The domain policy covers `:read` and leaves `:open` uncovered.
  """

  use Ash.Resource,
    domain: AshCredoFixtures.ActionPolicies,
    authorizers: [Ash.Policy.Authorizer]

  actions do
    defaults [:read]

    create :open do
      accept []
    end
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.ActionPolicies do
  @moduledoc "`ActionWithoutPolicy` domain fixture with a domain-level policy."

  use Ash.Domain,
    validate_config_inclusion?: false,
    extensions: [Ash.Policy.Authorizer]

  resources do
    resource AshCredoFixtures.ActionPolicies.UnderDomain
  end

  policies do
    policy action_type(:read) do
      authorize_if always()
    end
  end
end
