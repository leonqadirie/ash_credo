defmodule AshCredo.Introspection.CompiledTest do
  @moduledoc """
  Tests the public accessors of the compiled-introspection gateway and
  their error propagation. Each resolves against the loadable
  `AshCredoFixtures.*` resources.
  """
  use AshCredo.CheckCase, clear_cache: true

  alias AshCredo.Introspection.Compiled

  @post AshCredoFixtures.Blog.Post
  @plain AshCredoFixtures.Plain

  describe "macros/1" do
    test "preserves exact macro arities, including default arguments" do
      assert {:ok, macros} = Compiled.macros(AshCredoFixtures.FakeMacros)

      assert macros ==
               MapSet.new([
                 {:do_thing, 1},
                 {:other, 2},
                 {:with_default, 1},
                 {:with_default, 2},
                 {:no_args, 0}
               ])

      refute MapSet.member?(macros, {:do_thing, 2})
      refute MapSet.member?(macros, {:regular, 1})
    end
  end

  describe "functions/1" do
    test "returns exported functions, excluding macros" do
      assert {:ok, functions} = Compiled.functions(AshCredoFixtures.FakeMacros)

      assert MapSet.member?(functions, {:do_thing, 2})
      refute MapSet.member?(functions, {:do_thing, 1})
    end

    test "returns :not_loadable for a module that does not exist" do
      assert Compiled.functions(AshCredoFixtures.DoesNotExist) == {:error, :not_loadable}
    end
  end

  describe "specs/1" do
    test "returns the typespecs compiled into the module" do
      assert Enum.any?(Compiled.specs(Compiled), &match?({{:specs, 1}, _}, &1))
    end

    test "returns [] for a module that does not exist" do
      assert Compiled.specs(AshCredoFixtures.DoesNotExist) == []
    end
  end

  describe "resource aspect accessors" do
    test "domain/1 returns the declared domain" do
      assert Compiled.domain(@post) == {:ok, AshCredoFixtures.Blog}
    end

    test "actions/1 returns the resolved action structs" do
      assert {:ok, actions} = Compiled.actions(@post)
      assert Enum.any?(actions, &(&1.name == :read and &1.type == :read))
    end

    test "attributes/1 returns the resolved attribute structs" do
      assert {:ok, attributes} = Compiled.attributes(@post)
      assert Enum.any?(attributes, &(&1.name == :id))
    end
  end

  describe "inspect_module/1" do
    test "returns the resource's interfaces, primary key and embedded flag" do
      assert {:ok, info} = Compiled.inspect_module(@post)
      assert Enum.any?(info.interfaces, &(&1.name == :archive))
      assert info.primary_key == [:id]
      assert info.resource?
      refute info.embedded?
    end

    test "returns the calculation interfaces" do
      assert {:ok, %{calculation_interfaces: [_ | _]}} =
               Compiled.inspect_module(AshCredoFixtures.Blog.WithCalcInterface)
    end

    test "returns the declared identities" do
      assert {:ok, %{identities: identities}} =
               Compiled.inspect_module(AshCredoFixtures.Accounts.Profile)

      assert Enum.any?(identities, &(&1.name == :unique_email))
    end

    test "returns the authorizers and policies, or no policies without an authorizer" do
      assert {:ok, %{authorizers: authorizers, policies: [_ | _]}} =
               Compiled.inspect_module(AshCredoFixtures.Blog.WithAuthorizerAndPolicies)

      assert Ash.Policy.Authorizer in authorizers
      assert {:ok, %{policies: []}} = Compiled.inspect_module(@post)
    end
  end

  describe "policy_entities/1" do
    test "keeps policy groups nested and returns the field policies" do
      assert {:ok, %{policies: policies, field_policies: [_ | _]}} =
               Compiled.policy_entities(AshCredoFixtures.Policies.Valid)

      assert Enum.any?(policies, &is_struct(&1, Ash.Policy.PolicyGroup))
    end

    test "every entity carries the file and line that declared it" do
      assert {:ok, %{policies: [policy | _]}} =
               Compiled.policy_entities(AshCredoFixtures.Policies.Valid)

      anno = policy.__spark_metadata__.anno
      assert to_string(:erl_anno.file(anno)) =~ "policy_fixtures.ex"
      assert :erl_anno.line(anno) > 0
    end

    test "returns empty lists for a resource without an authorizer" do
      assert Compiled.policy_entities(@post) == {:ok, %{policies: [], field_policies: []}}
    end

    test "propagates the lookup error" do
      assert Compiled.policy_entities(Totally.Fake.Resource) == {:error, :not_loadable}
    end
  end

  describe "action/2" do
    test "returns the action struct for a known action" do
      assert {:ok, action} = Compiled.action(@post, :read)
      assert action.name == :read
    end

    test "returns :unknown_action for an undefined action" do
      assert Compiled.action(@post, :nope) == {:error, :unknown_action}
    end
  end

  describe "entity_location/1" do
    test "returns the absolute file and the line that declare the entity" do
      assert {:ok, %{policies: [policy | _]}} =
               Compiled.policy_entities(AshCredoFixtures.Policies.Valid)

      path = Path.expand("test/support/fixtures/policy_fixtures.ex")
      assert {^path, line} = Compiled.entity_location(policy)
      assert path |> File.stream!() |> Enum.at(line - 1) =~ "bypass action(:read) do"
    end

    test "returns nil for an entity without a usable annotation" do
      assert Compiled.entity_location(%{__spark_metadata__: nil}) == nil
      assert Compiled.entity_location(%{__spark_metadata__: %{anno: nil}}) == nil
      assert Compiled.entity_location(%{__spark_metadata__: %{anno: [location: 3]}}) == nil
      assert Compiled.entity_location(%{__spark_metadata__: %{anno: [file: ~c"a.ex"]}}) == nil
      assert Compiled.entity_location(%{name: :no_metadata}) == nil
    end

    test "accepts a line without a column and expands a relative file" do
      entity = %{__spark_metadata__: %{anno: [file: ~c"lib/a.ex", location: {7, 3}]}}

      assert Compiled.entity_location(entity) == {Path.expand("lib/a.ex"), 7}
    end
  end

  describe "domain_policies/1" do
    test "returns the domain's policies" do
      assert [%{condition: [{Ash.Policy.Check.ActionType, opts}]}] =
               Compiled.domain_policies(AshCredoFixtures.ActionPolicies)

      assert opts[:type] == [:read]
    end

    test "returns [] for nil, a domain without policies, and a module that is no domain" do
      assert Compiled.domain_policies(nil) == []
      assert Compiled.domain_policies(AshCredoFixtures.Blog) == []
      assert Compiled.domain_policies(AshCredoFixtures.Blog.Post) == []
      assert Compiled.domain_policies(Totally.Fake.Domain) == []
    end

    test "returns [] when Ash is not available" do
      AshCredo.Cache.put({Compiled, :ash_available?}, false)
      on_exit(&AshCredo.Cache.clear/0)

      assert Compiled.domain_policies(AshCredoFixtures.ActionPolicies) == []
    end
  end

  describe "domain_resources/1" do
    test "returns the registered resources in order, each with its source location" do
      assert {:ok, entries} = Compiled.domain_resources(AshCredoFixtures.Authorizers)

      assert Enum.map(entries, & &1.resource) == [
               AshCredoFixtures.Authorizers.Guarded,
               AshCredoFixtures.Authorizers.Open,
               AshCredoFixtures.Authorizers.OpenWithInterface,
               AshCredoFixtures.Authorizers.NoActions,
               AshCredoFixtures.Authorizers.ViaFragment,
               AshCredoFixtures.Authorizers.Generated
             ]

      assert [{own_file, _}, {own_file, _}, {own_file, _}, {own_file, _}, {fragment_file, _}, nil] =
               Enum.map(entries, & &1.location)

      assert own_file == Path.expand("test/support/fixtures/authorizer_fixtures.ex")
      assert fragment_file == Path.expand("test/support/fixtures/authorizer_fragment_fixtures.ex")
    end

    test "returns :not_a_domain for a loaded module that is not a domain" do
      assert Compiled.domain_resources(@post) == {:error, :not_a_domain}
      assert Compiled.domain_resources(@plain) == {:error, :not_a_domain}
    end

    test "returns :not_loadable for a module that cannot be loaded" do
      assert Compiled.domain_resources(Totally.Fake.Domain) == {:error, :not_loadable}
    end

    test "returns :ash_missing when Ash is unavailable" do
      AshCredo.Cache.put({Compiled, :ash_available?}, false)
      on_exit(&AshCredo.Cache.clear/0)

      assert Compiled.domain_resources(AshCredoFixtures.Authorizers) == {:error, :ash_missing}
    end
  end

  describe "domain-level interface lookups" do
    @figure AshCredoFixtures.Blog.Figure

    test "domain_interfaces/2 returns both action and calculation interfaces" do
      definitions = Compiled.domain_interfaces(AshCredoFixtures.Blog, @figure)

      assert Enum.any?(definitions, &match?(%Ash.Resource.Interface{name: :list_figures}, &1))

      assert Enum.any?(
               definitions,
               &match?(%Ash.Resource.CalculationInterface{name: :figure_total_value}, &1)
             )
    end

    test "domain_interface/3 skips calculation interfaces" do
      assert %Ash.Resource.Interface{name: :list_figures} =
               Compiled.domain_interface(AshCredoFixtures.Blog, @figure, :read)

      assert Compiled.domain_interface(AshCredoFixtures.Blog, @figure, :draft) == nil
    end

    test "find_interface/2 rejects the nil action name of a calculation interface" do
      definitions = Compiled.domain_interfaces(AshCredoFixtures.Blog, @figure)
      calc_iface = Enum.find(definitions, &match?(%Ash.Resource.CalculationInterface{}, &1))
      action_name = Compiled.interface_action_name(calc_iface)

      assert_raise FunctionClauseError, fn ->
        Compiled.find_interface(definitions, action_name)
      end
    end

    test "interface_action_name/1 prefers the explicit action over the name" do
      {:ok, %{interfaces: interfaces}} = Compiled.inspect_module(@post)

      assert interfaces
             |> Enum.find(&(&1.name == :published_posts))
             |> Compiled.interface_action_name() == :published

      assert interfaces |> Enum.find(&(&1.name == :archive)) |> Compiled.interface_action_name() ==
               :archive
    end

    test "interface_action_name/1 returns nil for a calculation interface" do
      calc_iface =
        AshCredoFixtures.Blog
        |> Compiled.domain_interfaces(@figure)
        |> Enum.find(&match?(%Ash.Resource.CalculationInterface{}, &1))

      assert Compiled.interface_action_name(calc_iface) == nil
    end

    test "code_interface_bang/2 resolves a domain define_calculation" do
      assert {:ok,
              %{
                scope: :domain,
                interface: %Ash.Resource.CalculationInterface{name: :figure_total_value},
                resource: @figure
              }} = Compiled.code_interface_bang(AshCredoFixtures.Blog, :figure_total_value!)
    end

    test "code_interface_bang/2 resolves a define_calculation named like an action" do
      for module <- [AshCredoFixtures.Blog, @figure] do
        assert {:ok, %{interface: %Ash.Resource.CalculationInterface{name: :draft} = iface}} =
                 Compiled.code_interface_bang(module, :draft!)

        assert Compiled.interface_action_name(iface) == nil
      end
    end
  end

  describe "error propagation through the accessors" do
    test "a non-resource module yields :not_a_resource" do
      assert Compiled.inspect_module(@plain) == {:error, :not_a_resource}
      assert Compiled.actions(@plain) == {:error, :not_a_resource}
      assert Compiled.action(@plain, :read) == {:error, :not_a_resource}
    end

    test "a module raising mid-introspection yields :not_loadable instead of crashing" do
      half_purged = AshCredoFixtures.HalfPurgedResource

      assert Compiled.inspect_module(half_purged) == {:error, :not_loadable}
      assert Compiled.attributes(half_purged) == {:error, :not_loadable}
    end
  end
end
