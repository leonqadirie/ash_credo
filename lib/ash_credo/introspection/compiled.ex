defmodule AshCredo.Introspection.Compiled do
  @moduledoc """
  Introspection that reads **compiled BEAM metadata**, a wrapper around
  `Ash.Resource.Info` and `Ash.Domain.Info`.

  This module is a sibling of `AshCredo.Introspection` (AST-level) and
  `AshCredo.Introspection.AshCallScanner` (AST-level Ash call
  discovery). It's the module that reaches for the compiled artifact: it
  loads target modules on demand, reads their DSL metadata through Ash's
  own introspection API, and caches the results per module in the
  run-scoped `AshCredo.Cache`, so repeated lookups in a single
  `mix credo` run are cheap.

  The cache is a named ETS table owned by a supervised GenServer (see
  `AshCredo.Cache`). Credo dispatches each check and source_file pair
  into its own short-lived Task.Supervised process, so the table must
  not be owned by any of those tasks; the dedicated owner keeps it alive
  across arbitrary task churn. `AshCredo.init/1` clears the table at the
  run boundaries, so cached metadata never goes stale across runs in a
  long-lived VM.

  Checks in `AshCredo` that need authoritative metadata about a
  referenced module (its domain, its actions, its code interfaces,
  whether it's even an Ash resource) call into this module instead of
  scanning the source AST for that data.

  ## Error modes

    * `{:error, :ash_missing}` - Ash itself is not loaded in the VM
      running Credo. This happens when `ash_credo` is used in a project
      that doesn't depend on Ash. Callers should treat this as
      "Ash-aware checks are a no-op in this project" and emit a single
      diagnostic.
    * `{:error, :not_loadable}` - `Code.ensure_loaded/1` returned an
      error, typically because the host project hasn't been compiled
      yet. The caller should surface a "run `mix compile` first" hint.
    * `{:error, :not_a_resource}` - the module loaded successfully but
      is not an Ash resource. Checks targeting resources should silently
      skip it.
  """

  # Ash is not a runtime dependency of ash_credo - users bring their own.
  # Suppress compile-time warnings for the remote calls below; they are
  # guarded at runtime by `ash_available?/0`.
  alias Ash.Resource.Info, as: ResourceInfo
  alias Ash.Type.NewType
  alias AshCredo.Cache
  alias Spark.Dsl.Extension

  @compile {:no_warn_undefined,
            [
              Ash.Resource.Info,
              Ash.Domain.Info,
              Ash.Policy.Info,
              Ash.Policy.Authorizer,
              Spark.Dsl.Extension,
              Ash.Type,
              Ash.Type.NewType
            ]}

  # Tags that namespace the per-key entries inside the shared cache table.
  @cache_key_tag {__MODULE__, :cache}
  @domain_refs_key_tag {__MODULE__, :domain_refs}
  @macros_key_tag {__MODULE__, :macros}
  @functions_key_tag {__MODULE__, :functions}
  @specs_key_tag {__MODULE__, :specs}
  @enclosing_domain_key_tag {__MODULE__, :enclosing_domain}
  @code_interface_bang_key_tag {__MODULE__, :code_interface_bang}
  @ash_available_key {__MODULE__, :ash_available?}
  @domain_check_key_tag {__MODULE__, :domain?}
  @callback_module_key_tag {__MODULE__, :ash_callback_module?}
  @ash_missing_warned_key {__MODULE__, :ash_missing_warned}
  @not_loadable_warned_key_tag {__MODULE__, :not_loadable_warned}

  # Behaviours that mark a module as an Ash resource auxiliary, i.e. a
  # module that gets attached to a resource via `change`, `preparation`,
  # `validation`, `calculate`, or a `manual` action option. These modules
  # don't themselves declare a `:domain`, but conventionally belong to
  # the domain of the resource that references them.
  @ash_callback_behaviours [
    Ash.Resource.Change,
    Ash.Resource.Preparation,
    Ash.Resource.Validation,
    Ash.Resource.Calculation,
    Ash.Resource.ManualCreate,
    Ash.Resource.ManualUpdate,
    Ash.Resource.ManualDestroy,
    Ash.Resource.ManualRead
  ]

  @type info_map :: %{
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

  @type error ::
          :ash_missing | :not_loadable | :not_a_resource | :not_a_domain | :unknown_action

  @doc """
  Returns `true` if `Ash.Resource.Info` is loadable in the current VM.

  Cached after the first call, so subsequent calls are essentially free.
  """
  @spec ash_available?() :: boolean()
  def ash_available? do
    case Cache.get(@ash_available_key, :unknown) do
      :unknown ->
        available? =
          Code.ensure_loaded?(Ash.Resource.Info) and Code.ensure_loaded?(Ash.Domain.Info)

        Cache.put(@ash_available_key, available?)
        available?

      cached ->
        cached
    end
  end

  @doc """
  Returns a map of introspection facts about `module`, or an error tuple.

  The map has the keys `:resource?`, `:domain`, `:interfaces`,
  `:actions`. Results are cached per module.
  """
  @spec inspect_module(module()) :: {:ok, info_map()} | {:error, error()}
  def inspect_module(module) when is_atom(module) do
    if ash_available?() do
      Cache.memoize({@cache_key_tag, module}, fn -> do_inspect(module) end)
    else
      {:error, :ash_missing}
    end
  end

  @doc "Returns the resource's declared domain, or `nil` if it has none."
  @spec domain(module()) :: {:ok, module() | nil} | {:error, error()}
  def domain(module) do
    case inspect_module(module) do
      {:ok, %{domain: domain}} -> {:ok, domain}
      error -> error
    end
  end

  @doc "Returns the resource's list of `%Ash.Resource.Interface{}` entries."
  @spec interfaces(module()) :: {:ok, [struct()]} | {:error, error()}
  def interfaces(module) do
    case inspect_module(module) do
      {:ok, %{interfaces: interfaces}} -> {:ok, interfaces}
      error -> error
    end
  end

  @doc "Returns the resource's list of `%Ash.Resource.CalculationInterface{}` entries."
  @spec calculation_interfaces(module()) :: {:ok, [struct()]} | {:error, error()}
  def calculation_interfaces(module) do
    case inspect_module(module) do
      {:ok, %{calculation_interfaces: ifaces}} -> {:ok, ifaces}
      error -> error
    end
  end

  @doc "Returns the resource's list of action structs (fully resolved)."
  @spec actions(module()) :: {:ok, [struct()]} | {:error, error()}
  def actions(module) do
    case inspect_module(module) do
      {:ok, %{actions: actions}} -> {:ok, actions}
      error -> error
    end
  end

  @doc "Returns the resource's list of attribute structs (fully resolved)."
  @spec attributes(module()) :: {:ok, [struct()]} | {:error, error()}
  def attributes(module) do
    case inspect_module(module) do
      {:ok, %{attributes: attributes}} -> {:ok, attributes}
      error -> error
    end
  end

  @doc "Returns the resource's primary key attribute names as a list of atoms."
  @spec primary_key(module()) :: {:ok, [atom()]} | {:error, error()}
  def primary_key(module) do
    case inspect_module(module) do
      {:ok, %{primary_key: keys}} -> {:ok, keys}
      error -> error
    end
  end

  @doc "Returns the resource's identity entries (each with `:name` and `:keys`)."
  @spec identities(module()) :: {:ok, [struct()]} | {:error, error()}
  def identities(module) do
    case inspect_module(module) do
      {:ok, %{identities: identities}} -> {:ok, identities}
      error -> error
    end
  end

  @doc "Returns the resource's list of authorizer modules (e.g. `Ash.Policy.Authorizer`)."
  @spec authorizers(module()) :: {:ok, [module()]} | {:error, error()}
  def authorizers(module) do
    case inspect_module(module) do
      {:ok, %{authorizers: authorizers}} -> {:ok, authorizers}
      error -> error
    end
  end

  @doc """
  Returns the resource's policy entries from `Ash.Policy.Info.policies/1`.
  Returns `[]` for resources that don't declare `Ash.Policy.Authorizer`.
  """
  @spec policies(module()) :: {:ok, [struct()]} | {:error, error()}
  def policies(module) do
    case inspect_module(module) do
      {:ok, %{policies: policies}} -> {:ok, policies}
      error -> error
    end
  end

  @doc """
  Returns the resource's `policies` and `field_policies` entities as
  Spark stores them: `policy_group` entries keep their nested policies
  instead of being flattened, and no entity carries a defaulted access
  type. Every entity keeps its `__spark_metadata__` source annotation,
  which names the file and line that declared it. Both lists are `[]`
  for resources without `Ash.Policy.Authorizer`.
  """
  @spec policy_entities(module()) ::
          {:ok, %{policies: [struct()], field_policies: [struct()]}} | {:error, error()}
  def policy_entities(module) do
    case inspect_module(module) do
      {:ok, _info} ->
        {:ok,
         %{
           policies: read_entities(module, [:policies]),
           field_policies: read_entities(module, [:field_policies])
         }}

      error ->
        error
    end
  end

  defp read_entities(module, path) do
    Extension.get_entities(module, path)
  rescue
    # Spark raises `ArgumentError` when `module` is not a Spark DSL
    # module, or `UndefinedFunctionError` if it was purged.
    _ in [ArgumentError, UndefinedFunctionError] -> []
  end

  @doc """
  Returns a ` Did you mean `:name`?` suffix naming the action in
  `known_actions` most similar to `target_name` (jaro distance >= 0.75),
  or `""` when no action is close enough. The comparison is pure string
  similarity over the already-resolved action list.
  """
  @spec action_name_hint([struct()], atom()) :: String.t()
  def action_name_hint(known_actions, target_name)
      when is_list(known_actions) and is_atom(target_name) do
    target_str = Atom.to_string(target_name)

    scored =
      known_actions
      |> Enum.map(fn action ->
        {action.name, String.jaro_distance(target_str, Atom.to_string(action.name))}
      end)
      |> Enum.filter(fn {_, score} -> score >= 0.75 end)

    case scored do
      [] ->
        ""

      candidates ->
        {name, _score} = Enum.max_by(candidates, &elem(&1, 1))
        " Did you mean `#{inspect(name)}`?"
    end
  end

  @doc """
  Returns the list of resources registered in `domain`'s
  `resources do ... end` block, or an error tuple if `domain` is not a
  loaded Ash.Domain.
  """
  @spec domain_resources(module()) :: {:ok, [module()]} | {:error, error()}
  def domain_resources(module) when is_atom(module) do
    with :ok <- ensure_ash_available(),
         :ok <- ensure_loadable(module),
         :ok <- ensure_domain(module) do
      {:ok, Ash.Domain.Info.resources(module)}
    end
  end

  defp ensure_ash_available do
    if ash_available?(), do: :ok, else: {:error, :ash_missing}
  end

  defp ensure_loadable(module) do
    case Code.ensure_loaded(module) do
      {:module, _} -> :ok
      _ -> {:error, :not_loadable}
    end
  end

  defp ensure_domain(module) do
    if domain?(module), do: :ok, else: {:error, :not_a_domain}
  end

  @doc """
  Returns the action struct for `action_name` on `module`, or
  `{:error, :unknown_action}` if the action doesn't exist.
  """
  @spec action(module(), atom()) :: {:ok, struct()} | {:error, error()}
  def action(module, action_name) when is_atom(action_name) do
    case inspect_module(module) do
      {:ok, _info} ->
        case ResourceInfo.action(module, action_name) do
          nil -> {:error, :unknown_action}
          action -> {:ok, action}
        end

      error ->
        error
    end
  end

  @doc """
  Returns the set of `{name, arity}` macro signatures that `module` defines
  (read from `module.__info__(:macros)`), or `{:error, :not_loadable}` if
  the module cannot be loaded. Cached per module in the run-scoped
  `AshCredo.Cache`.

  Unlike `inspect_module/1`, this doesn't require the target to be an
  Ash resource. It works for any compiled Elixir module and exists so
  checks can find a module's macros without hardcoding a list that
  drifts from reality when upstream adds or renames macros.

  Used by `Warning.MissingMacroDirective` to resolve its configured
  `macro_modules` list to exact macro sets per module.
  """
  @spec macros(module()) :: {:ok, MapSet.t({atom(), arity()})} | {:error, :not_loadable}
  def macros(module) when is_atom(module) do
    Cache.memoize({@macros_key_tag, module}, fn -> exports(module, :macros) end)
  end

  @doc """
  Returns the set of `{name, arity}` function signatures that `module`
  exports (read from `module.__info__(:functions)`), or
  `{:error, :not_loadable}` if the module cannot be loaded. Cached per
  module in the run-scoped `AshCredo.Cache`.

  Like `macros/1`, this works for any compiled Elixir module. Checks use
  it to read export lists live instead of hardcoding names that drift
  when upstream adds or renames functions.
  """
  @spec functions(module()) :: {:ok, MapSet.t({atom(), arity()})} | {:error, :not_loadable}
  def functions(module) when is_atom(module) do
    Cache.memoize({@functions_key_tag, module}, fn -> exports(module, :functions) end)
  end

  defp exports(module, kind) do
    with {:module, ^module} <- Code.ensure_loaded(module),
         true <- function_exported?(module, :__info__, 1) do
      {:ok, MapSet.new(module.__info__(kind))}
    else
      _ -> {:error, :not_loadable}
    end
  rescue
    # TOCTOU: module purged between the `function_exported?` check and the
    # `__info__/1` call.
    UndefinedFunctionError -> {:error, :not_loadable}
  end

  @doc """
  Returns the typespecs that `module`'s BEAM file carries, in the shape
  `Code.Typespec.fetch_specs/1` returns. Returns `[]` when the module
  cannot be loaded or was compiled without debug info. Cached per module
  in the run-scoped `AshCredo.Cache`.
  """
  @spec specs(module()) :: [tuple()]
  def specs(module) when is_atom(module) do
    Cache.memoize({@specs_key_tag, module}, fn ->
      case Code.Typespec.fetch_specs(module) do
        {:ok, specs} -> specs
        :error -> []
      end
    end)
  end

  @doc "Returns `true` if `module` is an Ash resource loadable in this VM."
  @spec resource?(module()) :: boolean()
  def resource?(module) when is_atom(module) do
    match?({:ok, %{resource?: true}}, inspect_module(module))
  end

  @doc """
  Returns `true` if `module` is a loaded Ash resource flagged as embedded
  (via `Ash.Resource.Info.embedded?/1`). Returns `false` for non-embedded
  resources, non-resources, and unloadable modules.
  """
  @spec embedded?(module()) :: boolean()
  def embedded?(module) when is_atom(module) do
    match?({:ok, %{embedded?: true}}, inspect_module(module))
  end

  @doc """
  Returns `true` if `module` is an Ash domain loadable in this VM.

  Determined by the `spark_is/0` function that Spark DSL modules inject.
  Cached per module, so only the first probe of a given module pays the
  `Code.ensure_loaded/1` filesystem search on negative results.
  """
  @spec domain?(module()) :: boolean()
  def domain?(module) when is_atom(module) do
    Cache.memoize({@domain_check_key_tag, module}, fn -> compute_domain?(module) end)
  end

  defp compute_domain?(module) do
    ash_available?() and
      match?({:module, _}, Code.ensure_loaded(module)) and
      function_exported?(module, :spark_is, 0) and
      module.spark_is() == Ash.Domain
  end

  @doc """
  Returns `true` if `module` implements one of the Ash resource auxiliary
  behaviours (`Ash.Resource.Change`, `Preparation`, `Validation`,
  `Calculation`, or any of the `Manual*` action behaviours).

  Detected by inspecting the module's `:behaviour` attribute, which
  `use Ash.Resource.Change` and its siblings populate at compile time.
  Cached per module, so only the first probe pays the
  `Code.ensure_loaded/1` cost.
  """
  @spec ash_callback_module?(module()) :: boolean()
  def ash_callback_module?(module) when is_atom(module) do
    Cache.memoize({@callback_module_key_tag, module}, fn ->
      compute_ash_callback_module?(module)
    end)
  end

  defp compute_ash_callback_module?(module) do
    with true <- ash_available?(),
         {:module, _} <- Code.ensure_loaded(module) do
      module_behaviours(module)
      |> Enum.any?(&(&1 in @ash_callback_behaviours))
    else
      _ -> false
    end
  end

  defp module_behaviours(module) do
    module.module_info(:attributes)
    |> Keyword.get_values(:behaviour)
    |> List.flatten()
  rescue
    # TOCTOU: module purged after the caller's `Code.ensure_loaded/1`.
    UndefinedFunctionError -> []
  end

  @doc """
  Given a list of resource- or domain-level interface definitions and an
  action name, returns the `%Ash.Resource.Interface{}` whose action
  matches, either via the explicit `:action` field or by name equality
  when the interface uses its own name as the action. Skips calculation
  interfaces. Returns `nil` when there is no match.
  """
  @spec find_interface([struct()], atom()) :: struct() | nil
  def find_interface(interfaces, action_name)
      when is_list(interfaces) and is_atom(action_name) and not is_nil(action_name) do
    Enum.find(interfaces, &(interface_action_name(&1) == action_name))
  end

  @doc """
  Returns the action an `%Ash.Resource.Interface{}` targets: its explicit
  `:action`, or its own `:name` when it has none. Returns `nil` for every
  other struct, including `%Ash.Resource.CalculationInterface{}`, which
  has no `:action` field. Read an interface's action only through this
  function: it is the one place that tells the structs apart, so callers
  can pass mixed lists without filtering them first.

  The match is on `__struct__` rather than a struct literal because Ash
  is a dev/test-only dependency: the literal fails to compile wherever
  AshCredo compiles without Ash.
  """
  @spec interface_action_name(struct()) :: atom() | nil
  def interface_action_name(%{__struct__: Ash.Resource.Interface} = iface),
    do: iface.action || iface.name

  def interface_action_name(_iface), do: nil

  @doc """
  Returns `{:ok, info}` if `Mod.fun!` resolves to an Ash code-interface
  bang, i.e. `Mod` is either a resource whose `code_interface` defines
  `fun` without the trailing `!`, or a domain whose `resources` block
  declares a matching `define` or `define_calculation`. `info` is
  `%{scope: :resource | :domain, interface: struct(), resource: module()}`.
  `:interface` holds an `%Ash.Resource.Interface{}` for a `define` or an
  `%Ash.Resource.CalculationInterface{}` for a `define_calculation`; only
  the former has an `:action` field. `:resource` is the resource the interface
  acts on: the same as `Mod` for the `:resource` scope, the
  domain-referenced target for the `:domain` scope.

  Returns `{:error, :not_code_interface}` for everything else, including
  non-bang function names, modules that aren't Ash resources or domains,
  and modules whose interfaces don't declare a matching name. Results
  (negatives included) are cached per `{module, fun}`, so repeated
  probes of non-Ash modules don't re-run `Code.ensure_loaded/1` on
  every call.

  The match is by interface `:name`, i.e. the generated function name,
  not by `:action`. For `define :publish_post, action: :publish`, the
  generated function is `publish_post!`, which matches against
  `iface.name == :publish_post`.
  """
  @spec code_interface_bang(module(), atom()) ::
          {:ok, %{scope: :resource | :domain, interface: struct(), resource: module() | nil}}
          | {:error, :not_code_interface | error()}
  def code_interface_bang(module, fun) when is_atom(module) and is_atom(fun) do
    Cache.memoize({@code_interface_bang_key_tag, module, fun}, fn ->
      do_code_interface_bang(module, fun)
    end)
  end

  defp do_code_interface_bang(module, fun) do
    fun_str = Atom.to_string(fun)

    if String.ends_with?(fun_str, "!") and ash_available?() do
      non_bang = String.trim_trailing(fun_str, "!")

      case resource_code_interface(module, non_bang) do
        {:ok, _info} = ok -> ok
        {:error, :not_code_interface} -> domain_code_interface(module, non_bang)
      end
    else
      {:error, :not_code_interface}
    end
  end

  defp resource_code_interface(module, non_bang) do
    case inspect_module(module) do
      {:ok, %{interfaces: ifaces, calculation_interfaces: calc_ifaces}} ->
        case Enum.find(ifaces ++ calc_ifaces, &interface_named?(&1, non_bang)) do
          nil -> {:error, :not_code_interface}
          iface -> {:ok, %{scope: :resource, interface: iface, resource: module}}
        end

      {:error, _} ->
        {:error, :not_code_interface}
    end
  end

  defp domain_code_interface(module, non_bang) do
    if domain?(module) do
      module
      |> cached_domain_references()
      |> Enum.find_value({:error, :not_code_interface}, &reference_match(&1, non_bang))
    else
      {:error, :not_code_interface}
    end
  end

  defp reference_match(ref, non_bang) do
    case Enum.find(ref.definitions, &interface_named?(&1, non_bang)) do
      nil -> nil
      iface -> {:ok, %{scope: :domain, interface: iface, resource: ref.resource}}
    end
  end

  defp interface_named?(%{name: name}, non_bang) when is_atom(name) do
    Atom.to_string(name) == non_bang
  end

  defp interface_named?(_iface, _non_bang), do: false

  @doc """
  Returns the domain-level interface definition for `resource`'s
  `action_name` declared in `domain`'s `resources do ... end` block, or
  `nil` if no matching definition exists. `domain == nil` is handled
  gracefully and returns `nil`.
  """
  @spec domain_interface(module() | nil, module(), atom()) :: struct() | nil
  def domain_interface(nil, _resource, _action_name), do: nil

  def domain_interface(domain, resource, action_name)
      when is_atom(domain) and is_atom(resource) and is_atom(action_name) do
    domain
    |> domain_interfaces(resource)
    |> find_interface(action_name)
  end

  @doc """
  Returns all interface definitions declared for `resource` in
  `domain`'s `resources do ... end` block, or `[]` if the domain doesn't
  reference the resource. The list mixes `%Ash.Resource.Interface{}`
  (`define`) with `%Ash.Resource.CalculationInterface{}`
  (`define_calculation`), and only the former has an `:action` field.
  """
  @spec domain_interfaces(module() | nil, module()) :: [struct()]
  def domain_interfaces(nil, _resource), do: []

  def domain_interfaces(domain, resource) when is_atom(domain) and is_atom(resource) do
    with true <- ash_available?(),
         {:module, _} <- Code.ensure_loaded(domain),
         ref when not is_nil(ref) <- resource_reference(domain, resource) do
      ref.definitions
    else
      _ -> []
    end
  end

  defp resource_reference(domain, resource) do
    domain
    |> cached_domain_references()
    |> Enum.find(fn ref -> ref.resource == resource end)
  end

  # Cached per domain in the run-scoped `AshCredo.Cache`. A domain's
  # reference list is constant for the VM lifetime (Ash sets it at
  # compile time), so we read it from Ash once per `mix credo` run and
  # reuse the same list for every subsequent `domain_interface/3` /
  # `domain_interfaces/2` lookup. This keeps `UseCodeInterface` at O(N)
  # across a file with N `Ash.*` calls into the same domain, not O(N*M).
  defp cached_domain_references(domain) do
    Cache.memoize({@domain_refs_key_tag, domain}, fn ->
      Ash.Domain.Info.resource_references(domain)
    end)
  end

  @doc """
  Builds a `:not_loadable` diagnostic for `module` only the first time
  it is seen this run. Subsequent calls for the same module return `[]`,
  so an unloadable resource produces at most ONE diagnostic across all
  compile-dependent checks per `mix credo` invocation. The
  check-and-insert is atomic across concurrent Credo tasks.

  `build_issue_fn` is a 0-arity function that returns a single
  `Credo.Issue.t()`. Checks with the standard message go through
  `AshCredo.Orchestration.unique_not_loadable_issues/4`, which wraps
  this function; checks with a custom message call this directly with
  their own `format_issue/2`.
  """
  @spec with_unique_not_loadable(module(), (-> struct())) :: [struct()]
  def with_unique_not_loadable(module, build_issue_fn)
      when is_atom(module) and is_function(build_issue_fn, 0) do
    if Cache.insert_new({@not_loadable_warned_key_tag, module}) do
      [build_issue_fn.()]
    else
      []
    end
  end

  @doc """
  Shared scaffold for compile-dependent checks. It wraps this common
  pattern:

    * If Ash is not loaded in the VM, bail out early with an
      `:ash_missing` diagnostic, emitted at most once per `mix credo`
      run across all compile-dependent checks.
    * Otherwise, run the check body.

  `missing_issue_fn` must be a 0-arity function that returns a single
  `Credo.Issue.t()`, typically a `format_issue/2` call. `format_issue/2`
  is a macro from `use Credo.Check`, so only the check module itself can
  build the call.

  `check_fn` is the 0-arity function that runs the actual check and
  returns the list of issues.

  Returns a list of issues either way.
  """
  @spec with_compiled_check((-> struct()), (-> [struct()])) :: [struct()]
  def with_compiled_check(missing_issue_fn, check_fn)
      when is_function(missing_issue_fn, 0) and is_function(check_fn, 0) do
    cond do
      ash_available?() -> check_fn.()
      Cache.insert_new(@ash_missing_warned_key) -> [missing_issue_fn.()]
      true -> []
    end
  end

  @doc """
  Walks `module`'s name segments upward and returns the innermost
  ancestor that is a loaded `Ash.Domain`, or `nil` when there is none.

  Checks use this to give Ash callback modules
  (`Change`/`Preparation`/`Validation`/`Calculation`/`Manual*`) a domain
  by namespace convention: `MyApp.Blog.Changes.Archive` resolves to
  `MyApp.Blog` when that module is a loaded domain.

  **This is a heuristic, not authoritative.** It's a namespace-convention
  guess, not a reverse lookup of the resources that actually reference
  the callback module. A "shared infrastructure" change module nested
  under one domain's namespace but serving resources in multiple domains
  gets classified under the namespace's domain, which can occasionally
  surface a misleading suggestion. That's an acceptable tradeoff for the
  common case of teams that organise callback modules under their owning
  domain.
  """
  @spec enclosing_domain(module()) :: module() | nil
  def enclosing_domain(module) when is_atom(module) do
    Cache.memoize({@enclosing_domain_key_tag, module}, fn -> compute_enclosing_domain(module) end)
  end

  defp compute_enclosing_domain(module) do
    segments = Module.split(module)

    (length(segments) - 1)..1//-1
    |> Enum.find_value(fn take_n ->
      candidate = Module.concat(Enum.take(segments, take_n))
      if domain?(candidate), do: candidate
    end)
  end

  @doc """
  Clears every cache entry: the per-module introspection results, the
  per-domain resource-reference lists, the `ash_available?` probe, and
  the one-shot `:ash_missing` / `:not_loadable` diagnostic flags.

  `AshCredo.init/1` calls this automatically at the start of every Credo
  run, so callers rarely need to invoke it directly. It's useful in
  tests that need a clean slate between assertions.
  """
  @spec clear_cache() :: :ok
  def clear_cache do
    Cache.clear()
  end

  @datetime_storage_types [
    :utc_datetime,
    :utc_datetime_usec,
    :naive_datetime,
    :naive_datetime_usec
  ]

  @doc """
  Returns `true` if `type` is a datetime attribute type, resolving
  through `Ash.Type.NewType.subtype_of/1` for custom NewTypes (e.g.
  `AshPostgres.TimestamptzUsec`) whose `storage_type/1` returns a
  DB-specific atom rather than a standard Ecto datetime type.
  """
  @spec datetime_type?(term()) :: boolean()
  def datetime_type?(type) when is_atom(type) and not is_nil(type) do
    type
    |> NewType.subtype_of()
    |> Ash.Type.storage_type([])
    |> Kernel.in(@datetime_storage_types)
  end

  def datetime_type?(_), do: false

  # ── Private ──

  defp do_inspect(module) do
    case Code.ensure_loaded(module) do
      {:module, ^module} ->
        if ResourceInfo.resource?(module) do
          {:ok,
           %{
             resource?: true,
             embedded?: ResourceInfo.embedded?(module),
             domain: ResourceInfo.domain(module),
             interfaces: ResourceInfo.interfaces(module),
             calculation_interfaces: ResourceInfo.calculation_interfaces(module),
             actions: ResourceInfo.actions(module),
             attributes: ResourceInfo.attributes(module),
             primary_key: ResourceInfo.primary_key(module),
             identities: ResourceInfo.identities(module),
             authorizers: ResourceInfo.authorizers(module),
             policies: read_policies(module)
           }}
        else
          {:error, :not_a_resource}
        end

      {:error, _reason} ->
        {:error, :not_loadable}
    end
  rescue
    # The `Ash.Resource.Info` accessors bottom out in `Spark.Dsl.Extension`,
    # which raises `ArgumentError` when `module` is not (or no longer) a
    # Spark DSL module and `UndefinedFunctionError` when it was purged.
    # Both can occur after `resource?/1` succeeded, if the module is
    # recompiled or purged mid-run; the memoized error also stops a
    # re-raise on every call.
    _ in [ArgumentError, UndefinedFunctionError] -> {:error, :not_loadable}
  end

  # Policies live in `Ash.Policy.Info` (a separate module from
  # `Ash.Resource.Info`). `Ash.Policy.Info.policies/1` always returns a
  # list - `[]` for resources without `Ash.Policy.Authorizer`.
  defp read_policies(module) do
    Ash.Policy.Info.policies(module)
  rescue
    # `policies/1` raises `ArgumentError` when `module` is not a Spark DSL
    # module, or `UndefinedFunctionError` if it was purged.
    _ in [ArgumentError, UndefinedFunctionError] -> []
  end
end
