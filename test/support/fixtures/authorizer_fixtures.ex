defmodule AshCredoFixtures.Authorizers.Guarded do
  @moduledoc """
  `MissingAuthorizer` happy-path fixture: the resource declares
  `Ash.Policy.Authorizer`, so the check must stay silent.
  """

  use Ash.Resource,
    domain: AshCredoFixtures.Authorizers,
    authorizers: [Ash.Policy.Authorizer]

  policies do
    policy always() do
      authorize_if always()
    end
  end

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.Authorizers.Open do
  @moduledoc """
  `MissingAuthorizer` failure-path fixture: the resource has an action
  and no authorizer.
  """

  use Ash.Resource, domain: AshCredoFixtures.Authorizers

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.Authorizers.OpenWithInterface do
  @moduledoc """
  `MissingAuthorizer` failure-path fixture: the domain registers the
  resource with a `do` block, and the resource has no authorizer.
  """

  use Ash.Resource, domain: AshCredoFixtures.Authorizers

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.Authorizers.NoActions do
  @moduledoc """
  `MissingAuthorizer` skip fixture: the resource has no authorizer and
  no actions, so it has nothing to authorize.
  """

  use Ash.Resource, domain: AshCredoFixtures.Authorizers

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.Authorizers.ViaFragment do
  @moduledoc """
  `MissingAuthorizer` failure-path fixture: a domain fragment in another
  file registers the resource, and the resource has no authorizer.
  """

  use Ash.Resource, domain: AshCredoFixtures.Authorizers

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.Authorizers.Generated do
  @moduledoc """
  `MissingAuthorizer` failure-path fixture: a transformer registers the
  resource, as an extension does for the resources it generates, so no
  `resource` line names it. The resource has no authorizer.
  """

  use Ash.Resource, domain: AshCredoFixtures.Authorizers

  actions do
    defaults [:read]
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshCredoFixtures.Authorizers.RegisterGenerated do
  @moduledoc """
  Registers `AshCredoFixtures.Authorizers.Generated` in the domain that
  uses `AshCredoFixtures.Authorizers.Extension`.
  """

  use Spark.Dsl.Transformer

  alias Ash.Domain.Dsl.ResourceReference
  alias Spark.Dsl.Transformer

  @impl true
  def transform(dsl_state) do
    reference = %ResourceReference{resource: AshCredoFixtures.Authorizers.Generated}

    {:ok, Transformer.add_entity(dsl_state, [:resources], reference, type: :append)}
  end
end

defmodule AshCredoFixtures.Authorizers.Extension do
  @moduledoc "Domain extension that runs `AshCredoFixtures.Authorizers.RegisterGenerated`."

  use Spark.Dsl.Extension, transformers: [AshCredoFixtures.Authorizers.RegisterGenerated]
end

defmodule AshCredoFixtures.Authorizers do
  @moduledoc """
  `MissingAuthorizer` domain fixture. Its own `resources` block, the
  fragment `AshCredoFixtures.Authorizers.MoreResources`, and the
  extension `AshCredoFixtures.Authorizers.Extension` each register
  resources.

  The test reads this file as the check's source, so it finds each
  expected line by searching for the `resource` entry.
  """

  use Ash.Domain,
    validate_config_inclusion?: false,
    extensions: [AshCredoFixtures.Authorizers.Extension],
    fragments: [AshCredoFixtures.Authorizers.MoreResources]

  resources do
    resource AshCredoFixtures.Authorizers.Guarded
    resource AshCredoFixtures.Authorizers.Open

    resource AshCredoFixtures.Authorizers.OpenWithInterface do
      define :list_open_with_interface, action: :read
    end

    resource AshCredoFixtures.Authorizers.NoActions
  end
end
