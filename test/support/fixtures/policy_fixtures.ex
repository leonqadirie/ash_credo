defmodule AshCredoFixtures.Policies.Typos do
  @moduledoc """
  `UnknownActionInPolicy` failure-path fixture. Every policy below names
  at least one action the resource does not define: in a condition, in a
  multi-line list, in a check, in a bypass, in a policy group and its
  nested policy, through a module attribute, and with one name in two
  policies.

  The test reads this file as the check's source, so it finds each
  expected line by searching for the misspelt name.
  """

  use Ash.Resource,
    domain: AshCredoFixtures.Blog,
    validate_domain_inclusion?: false,
    authorizers: [Ash.Policy.Authorizer]

  @attribute_actions [:read, :from_attribute]

  policies do
    policy action(:creat) do
      authorize_if always()
    end

    policy action([
             :read,
             :renam
           ]) do
      authorize_if always()
    end

    policy action_type(:destroy) do
      forbid_if action(:destro)
      authorize_if action([:destroy, :destroy_al])
    end

    bypass action(:reed) do
      authorize_if always()
    end

    policy_group action(:updates) do
      policy action(:rename_it) do
        authorize_if always()
      end
    end

    policy action(@attribute_actions) do
      authorize_if always()
    end

    policy action(:twice_named) do
      authorize_if always()
    end

    bypass action(:twice_named) do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: [], update: []]

    update :rename do
      accept [:title]
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, public?: true
  end
end

defmodule AshCredoFixtures.Policies.FieldTypos do
  @moduledoc """
  `UnknownActionInPolicy` failure-path fixture for `field_policies`: the
  condition names `:reads` and the check names `:lst`, and the resource
  defines neither.
  """

  use Ash.Resource,
    domain: AshCredoFixtures.Blog,
    validate_domain_inclusion?: false,
    authorizers: [Ash.Policy.Authorizer]

  policies do
    policy always() do
      authorize_if always()
    end
  end

  field_policies do
    field_policy :title, action(:reads) do
      authorize_if action(:lst)
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, public?: true
  end
end

defmodule AshCredoFixtures.Policies.FromFragment do
  @moduledoc """
  `UnknownActionInPolicy` fragment fixture: the resource's own policy
  names a valid action, and `AshCredoFixtures.Policies.SharedPolicies`
  contributes a policy that names the undefined `:archives`.
  """

  use Ash.Resource,
    domain: AshCredoFixtures.Blog,
    validate_domain_inclusion?: false,
    authorizers: [Ash.Policy.Authorizer],
    fragments: [AshCredoFixtures.Policies.SharedPolicies]

  policies do
    policy action(:read) do
      authorize_if always()
    end
  end

  actions do
    defaults [:read]

    update :archive do
      accept []
    end
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.Policies.Valid do
  @moduledoc """
  `UnknownActionInPolicy` happy-path fixture: every form the check reads
  (condition, list, check, bypass, policy group, field policy) names
  only actions the resource defines, so the check must stay silent. One
  hand-written check reference holds a list that is not all atoms, which
  the check must not read as action names.
  """

  use Ash.Resource,
    domain: AshCredoFixtures.Blog,
    validate_domain_inclusion?: false,
    authorizers: [Ash.Policy.Authorizer]

  policies do
    bypass action(:read) do
      authorize_if never()
    end

    policy action([:read, :create]) do
      authorize_if always()
    end

    policy action_type(:update) do
      forbid_if action(:rename)
      authorize_if action([:update, :rename])
      authorize_if {Ash.Policy.Check.Action, action: [:update, "not an atom"]}
    end

    policy_group action(:destroy) do
      policy action(:destroy) do
        authorize_if always()
      end
    end
  end

  field_policies do
    field_policy :title, action(:read) do
      authorize_if action(:read)
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: [], update: []]

    update :rename do
      accept [:title]
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, public?: true
  end
end
