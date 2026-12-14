defmodule AshCredo.Check.Warning.MissingAuthorizer do
  use AshCredo.CompiledCheck,
    base_priority: :high,
    category: :warning,
    tags: [:ash, :security],
    param_defaults: [
      excluded_resources: [],
      excluded_paths: AshCredo.PathFilter.default_excluded_paths()
    ],
    explanations: [
      check: """
      Flags each resource a domain registers that declares no authorizer.

          # Flagged - no authorizer
          defmodule MyApp.Blog.Post do
            use Ash.Resource, domain: MyApp.Blog
          end

          # Preferred
          defmodule MyApp.Blog.Post do
            use Ash.Resource,
              domain: MyApp.Blog,
              authorizers: [Ash.Policy.Authorizer]

            policies do
              policy action_type(:read) do
                authorize_if actor_present()
              end
            end
          end

      Ash authorizes an action only through the resource's authorizers.
      A resource without one runs no policy, so every caller can run
      every action, with or without an actor. Nothing fails, so the gap
      stays invisible until someone reads the resource.

      The check reads each domain's resolved resource list from the
      compiled domain. That list includes resources no source file
      defines, such as the version resources AshPaperTrail generates,
      and resources that fragments and extensions register.

      The check reports a resource on the `resource` line that registers
      it when the domain's own file holds that line. It reports every
      other resource on the domain's `use Ash.Domain` line and names the
      file that registers it.

      The check skips a resource without actions, which has nothing to
      authorize. It accepts any authorizer, not only
      `Ash.Policy.Authorizer`.

      ## Requirements

      Compile your project before running `mix credo`. If Ash is not
      available in the VM running Credo, the check is a no-op and emits a
      single diagnostic.

      ## Configuration

      List resources that are open on purpose in `excluded_resources`. A
      module entry matches that resource. A `Regex` entry matches against
      the resource's name as `inspect/1` prints it.

          {AshCredo.Check.Warning.MissingAuthorizer,
           excluded_resources: [MyApp.Catalog.Country, ~r/^MyApp\\.Lookup\\./]}
      """,
      params: [
        excluded_resources:
          "Resources to skip: modules, or regexes matched against the module name.",
        excluded_paths: "Paths or regexes for domain files the check skips."
      ]
    ]

  alias AshCredo.Introspection.Compiled, as: CompiledIntrospection
  alias AshCredo.Introspection.CompiledResource
  alias AshCredo.Orchestration
  alias AshCredo.PathFilter

  @impl AshCredo.CompiledCheck
  def active?(source_file, params) do
    excluded_paths = Params.get(params, :excluded_paths, __MODULE__)
    not PathFilter.excluded?(source_file.filename, excluded_paths)
  end

  @impl AshCredo.CompiledCheck
  def run_compiled(source_file, params) do
    excluded_resources = Params.get(params, :excluded_resources, __MODULE__)
    own_file = Path.expand(source_file.filename)

    Orchestration.flat_map_named_domain(source_file, params, fn domain, context, issue_meta ->
      domain
      |> CompiledIntrospection.domain_resources()
      |> Orchestration.with_resource_info(domain, context, issue_meta, __MODULE__, fn entries ->
        entries
        |> Enum.reject(&excluded?(&1.resource, excluded_resources))
        |> Enum.flat_map(&check_resource(&1, context, issue_meta, own_file))
      end)
    end)
  end

  defp excluded?(resource, excluded_resources) do
    Enum.any?(excluded_resources, fn
      %Regex{} = regex -> Regex.match?(regex, inspect(resource))
      entry -> entry == resource
    end)
  end

  defp check_resource(%{resource: resource, location: location}, context, issue_meta, own_file) do
    resource
    |> CompiledIntrospection.inspect_module()
    |> Orchestration.with_resource_info(resource, context, issue_meta, __MODULE__, fn info ->
      if unauthorized?(info) do
        [missing_authorizer_issue(resource, location, context, issue_meta, own_file)]
      else
        []
      end
    end)
  end

  defp unauthorized?(%CompiledResource{authorizers: [], actions: [_ | _]}), do: true
  defp unauthorized?(%CompiledResource{}), do: false

  defp missing_authorizer_issue(resource, {own_file, line}, _context, issue_meta, own_file) do
    format_issue(issue_meta,
      message: "Resource `#{inspect(resource)}` #{consequence()}",
      trigger: inspect(resource),
      line_no: line
    )
  end

  defp missing_authorizer_issue(resource, elsewhere, context, issue_meta, _own_file) do
    format_issue(issue_meta,
      message: "Resource `#{inspect(resource)}`, #{origin(elsewhere)}, #{consequence()}",
      line_no: context.use_line || 1
    )
  end

  defp origin(nil), do: "registered by a fragment or extension"
  defp origin({file, line}), do: "registered in `#{Path.relative_to_cwd(file)}:#{line}`"

  defp consequence do
    "has no authorizer, so Ash runs none of its actions through authorization. " <>
      "Add an authorizer such as `Ash.Policy.Authorizer`, or list the resource in " <>
      "`excluded_resources`."
  end
end
