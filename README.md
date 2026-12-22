# AshCredo

[![Hex.pm](https://img.shields.io/hexpm/v/ash_credo.svg)](https://hex.pm/packages/ash_credo)
[![HexDocs](https://img.shields.io/badge/hex-docs-blue.svg)](https://ash-credo.hexdocs.pm)
[![License: MIT](https://img.shields.io/badge/license-MIT-brightgreen.svg)](https://opensource.org/licenses/MIT)

AshCredo is an unofficial set of static analysis checks for the [Ash Framework](https://ash-hq.org), built as a [Credo](https://github.com/rrrene/credo) plugin.

AshCredo finds common anti-patterns, security pitfalls, and missing best practices in your Ash resources, domains, and the code that calls into them. Some checks analyse the unexpanded source AST. Others introspect the compiled modules and see the fully resolved DSL state, including anything Spark transformers and extensions contribute.

> [!WARNING]
> This project is experimental and might break frequently.

**Only the following checks are enabled by default.** All other checks are opt-in: enable them individually in your `.credo.exs` (see [Configuration](#configuration)).

- `Warning.CompileTimeDefault`
- `Warning.MissingBuiltinWrapper`
- `Warning.MissingMacroDirective`
- `Warning.PinnedTimeInExpression`

## Installation

AshCredo requires [Credo](https://credo.hexdocs.pm) to already be installed in your project.

### With Igniter (recommended)

If your project uses [Igniter](https://igniter.hexdocs.pm), a single command adds the dependency and registers the plugin in your `.credo.exs`:

```bash
mix igniter.install ash_credo@0.20.0
```

The explicit version prevents Igniter from generating a broad pre-1.0 requirement. Igniter pins a three-part version exactly, so if you prefer compatible patch updates, use the manual requirement below. The installer scopes `ash_credo` to `:dev`/`:test` and sets `runtime: false` automatically, matching how `credo` itself is typically declared. Pass `--only dev,test` if you'd like an early error when running from another `MIX_ENV`.

### Manual

Add `ash_credo` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:ash_credo, "~> 0.20.0", only: [:dev, :test], runtime: false}
  ]
end
```

Then fetch the dependency and register the plugin in your `.credo.exs`:

```bash
mix deps.get
```

```elixir
# .credo.exs
%{
  configs: [
    %{
      name: "default",
      plugins: [{AshCredo, []}]
    }
  ]
}
```

### Running

```bash
mix credo
```

If you have any compiled-introspection checks enabled, run `mix compile` before `mix credo`, typically via a Mix alias like `lint: ["compile", "credo --strict"]`. See [Checks that require a compiled project](#checks-that-require-a-compiled-project) for the full list and the rationale.

## Checks

| Check | Category | Priority | Default | Description |
|---|---|---|---|---|
| `ActionWithoutPolicy` | Warning | High | No | Flags actions that no policy of the resource or its domain can apply to. A resource with `Ash.Policy.Authorizer` forbids such an action for every actor, and Ash compiles it silently. **Requires a compiled project.** |
| `ActorOnCallOptions` | Warning | High | No | Flags `actor:`/`tenant:` passed in the options of `Ash.read!`/`Ash.create!`/... when the subject visibly went through a `for_*` builder. Per Ash's authorization usage rules, these options belong on the query, changeset, or input |
| `AuthorizeFalse` | Warning | High | No | Flags literal `authorize?: false` in Ash calls, action DSL, and (by default) anywhere else in the source |
| `AuthorizerWithoutPolicies` | Warning | High | No | Detects resources with `Ash.Policy.Authorizer` when neither the resource nor its domain defines a policy. **Requires a compiled project.** |
| `CompileTimeDefault` | Warning | High | Yes | Flags `default: DateTime.utc_now()` / `Ash.UUID.generate()` (missing the `&.../0` capture) on attributes and arguments. The call runs once at compile time, so every record gets the same frozen value |
| `EmptyDomain` | Warning | Normal | No | Flags domains with no resources registered |
| `MissingAuthorizer` | Warning | High | No | Flags each resource a domain registers that declares no authorizer, including resources no source file defines, such as the versions AshPaperTrail generates. Without an authorizer Ash runs no policy, so every caller can run every action. **Requires a compiled project** and **configurable**. |
| `MissingBuiltinWrapper` | Warning | High | Yes | Flags builtin change/validation/preparation/calculation functions (`set_attribute`, `present`, `build`, `concat`, ...) used without their `change`/`validate`/`prepare`/`calculate` wrapper in action bodies, pipelines, and global sections. The bare call compiles but is silently discarded. **Requires a compiled project.** |
| `MissingDomain` | Warning | Normal | No | Flags non-embedded resources that don't set the `domain:` option |
| `MissingMacroDirective` | Warning | High | Yes | Flags qualified calls to `Ash.Query`/`Ash.Expr` macros (`filter`, `expr`, ...) when the enclosing module has no matching module-level `require`/`import`. Catches the runtime `UndefinedFunctionError` that slips past the compiler when the macro argument is a bare runtime value. **Requires a compiled project** and **configurable**. |
| `OverlyPermissivePolicy` | Warning | High | No | Flags unscoped policies that authorize every request, through `authorize_if always()` or an equivalent such as `authorize_if true` or `authorize_unless never()` |
| `PinnedTimeInExpression` | Warning | High | Yes | Flags `^Date.utc_today()` / `^DateTime.utc_now()` in Ash expressions, also inside a larger pinned value such as `^DateTime.add(DateTime.utc_now(), -7, :day)` (frozen at compile time) |
| `RedundantValidation` | Warning | Normal | No | Flags `validate present(...)` on attributes that already have `allow_nil? false`. The constraint guarantees presence, so the validation is redundant (skips `allow_nil_input` escape hatches). **Requires a compiled project.** |
| `RepoCallInResource` | Warning | Normal | No | Flags Ecto `Repo` query calls (`query!`, `insert_all`, `update_all`, ...) inside resources and their change/validation/preparation/calculation/generic-action modules, where raw SQL can bypass tenant scoping, notifications, timestamps, and policies for rows beyond the one being acted on |
| `SensitiveAttributeExposed` | Warning | High | No | Flags sensitive attributes (password, token, secret, ...) not marked `sensitive?: true` |
| `SensitiveFieldInAccept` | Warning | High | No | Flags privilege-escalation fields (`is_admin`, `permissions`, ...) in `accept` lists |
| `UnknownAction` | Warning | High | No | Flags `Ash.*` calls referencing actions that don't exist on the resolved resource, including the `action:` option of `Ash.create`/`update`/`destroy`, with a fuzzy `Did you mean` hint. **Requires a compiled project.** |
| `UnknownActionInPolicy` | Warning | High | No | Flags policies and field policies whose `action(...)` check names an action the resource does not define, with a fuzzy `Did you mean` hint. Ash compiles the misspelt name silently, and the policy then never applies to the intended action. **Requires a compiled project.** |
| `WildcardAcceptOnAction` | Warning | High | No | Detects `accept :*` on `create`/`update`/soft `destroy` actions (mass-assignment risk) |
| `AnonymousFunctionInDsl` | Refactor | Normal | No | Flags `fn` and local `&` captures anywhere in the resource DSL, and remote captures where `change`/`validate`/`prepare`/`calculate` wrap them. Spark lifts each one into a generated function on the module that holds it. Anonymous changes and validations can never be atomic, and anonymous calculations can never supply an expression, so extract them into callback modules |
| `DirectiveInFunctionBody` | Refactor | Normal | No | Flags `require`/`import`/`alias` of configured modules (default `Ash.Query`, `Ash.Expr`) declared inside function bodies instead of at module level |
| `LargeResource` | Refactor | Low | No | Flags resource files exceeding 400 lines |
| `RaisingCall` | Refactor | Low | No | Flags Ash bang calls: top-level `Ash.read!`/`Ash.create!`/`Ash.Filter.parse!` plus code-interface bangs like `MyApp.Blog.create_post!`. Orphan bangs (those without a non-bang counterpart, e.g. `Ash.stream!`, `Ash.Seed.seed!`) are detected dynamically and skipped. Test directories are excluded by default. **Requires a compiled project.** |
| `UseCodeInterface` | Refactor | Normal | No | Flags `Ash.*` calls where both resource and action are literals, and names the exact code interface function to call instead. **Requires a compiled project** and **configurable** (see below). Pair it with `Warning.UnknownAction` for typo detection |
| `MissingCodeInterface` | Design | Low | No | Flags each action on non-embedded resources that has no code interface (resource- or domain-level). **Requires a compiled project.** |
| `MissingIdentity` | Design | Normal | No | Suggests identities for attributes like `email`, `username`, `slug` on non-embedded resources. **Requires a compiled project.** |
| `MissingPrimaryAction` | Design | Normal | No | Flags missing `primary?: true` when multiple actions of the same CRUD type exist (generic `:action` types are excluded). **Requires a compiled project.** |
| `MissingTimestamps` | Design | Normal | No | Suggests adding `timestamps()` to persisted resources. **Requires a compiled project.** |
| `ActionMissingDescription` | Readability | Low | No | Flags actions without a `description` |
| `BelongsToMissingAllowNil` | Readability | Normal | No | Flags `belongs_to` without an explicit `allow_nil?` |
| `CalculationMissingAllowNil` | Readability | Normal | No | Flags `calculate` without an explicit `allow_nil?` |

Checks that read the source and judge one DSL entity at a time, such as `CompileTimeDefault` or `WildcardAcceptOnAction`, also scan `Spark.Dsl.Fragment` modules declared `of: Ash.Resource`. They see one fragment at a time: `default_accept` is flagged only when an action in the same module can inherit it.

## Checks that require a compiled project

Several checks read Ash's runtime introspection (`Ash.Resource.Info`, `Ash.Domain.Info`, and `Ash.Policy.Info`) rather than the source AST.
They see the fully resolved resource state, including anything Spark transformers or extensions contribute, and catch bugs that pure AST scanning would miss: identities on AshAuthentication-injected `:email` attributes, fragment-spliced actions, extension-added authorizers, and so on.

- `Warning.ActionWithoutPolicy`
- `Warning.AuthorizerWithoutPolicies`
- `Warning.MissingAuthorizer`
- `Warning.MissingBuiltinWrapper`
- `Warning.MissingMacroDirective`
- `Warning.RedundantValidation`
- `Warning.UnknownAction`
- `Warning.UnknownActionInPolicy`
- `Refactor.RaisingCall`
- `Refactor.UseCodeInterface`
- `Design.MissingCodeInterface`
- `Design.MissingIdentity`
- `Design.MissingPrimaryAction`
- `Design.MissingTimestamps`

**Compile your project before running `mix credo`.** Otherwise these checks emit a configuration diagnostic and become a no-op.
Typically you chain the two commands in a Mix alias:

```elixir
# mix.exs
defp aliases do
  [
    lint: ["compile", "credo --strict"]
  ]
end
```

If a referenced resource can't be loaded, the checks emit one "could not load" issue for it per run, at the first place an enabled check needs it. `UnknownAction` reports it only for a call that names an action, and never in `.exs` files. If Ash itself isn't available in the VM running Credo, these checks emit a single shared diagnostic and become no-ops. You can disable any of them in `.credo.exs` if your workflow can't run `mix compile` beforehand.

## Configuration

Enable additional checks by adding them to the `extra` section of your `.credo.exs`:

```elixir
%{
  configs: [
    %{
      name: "default",
      plugins: [{AshCredo, []}],
      checks: %{
        extra: [
          # Enable checks
          {AshCredo.Check.Warning.AuthorizeFalse, []},
          {AshCredo.Check.Warning.SensitiveFieldInAccept, []},
          {AshCredo.Check.Warning.WildcardAcceptOnAction, []},

          # Enable with custom parameters
          {AshCredo.Check.Refactor.LargeResource, [max_lines: 250]},
          {AshCredo.Check.Warning.SensitiveAttributeExposed, [
            sensitive_names: ~w(password token secret api_key)a
          ]},
          {AshCredo.Check.Design.MissingIdentity, [
            identity_candidates: ~w(email username slug)a
          ]}
        ]
      }
    }
  ]
}
```

To enable **all** checks at once (the default-on checks listed above don't need an entry):

```elixir
checks: %{
  extra: [
    {AshCredo.Check.Warning.ActionWithoutPolicy, []},
    {AshCredo.Check.Warning.ActorOnCallOptions, []},
    {AshCredo.Check.Warning.AuthorizeFalse, []},
    {AshCredo.Check.Warning.AuthorizerWithoutPolicies, []},
    {AshCredo.Check.Warning.EmptyDomain, []},
    {AshCredo.Check.Warning.MissingAuthorizer, []},
    {AshCredo.Check.Warning.MissingDomain, []},
    {AshCredo.Check.Warning.OverlyPermissivePolicy, []},
    {AshCredo.Check.Warning.RedundantValidation, []},
    {AshCredo.Check.Warning.RepoCallInResource, []},
    {AshCredo.Check.Warning.SensitiveAttributeExposed, []},
    {AshCredo.Check.Warning.SensitiveFieldInAccept, []},
    {AshCredo.Check.Warning.UnknownAction, []},
    {AshCredo.Check.Warning.UnknownActionInPolicy, []},
    {AshCredo.Check.Warning.WildcardAcceptOnAction, []},
    {AshCredo.Check.Refactor.AnonymousFunctionInDsl, []},
    {AshCredo.Check.Refactor.DirectiveInFunctionBody, []},
    {AshCredo.Check.Refactor.LargeResource, []},
    {AshCredo.Check.Refactor.RaisingCall, []},
    {AshCredo.Check.Refactor.UseCodeInterface, []},
    {AshCredo.Check.Design.MissingCodeInterface, []},
    {AshCredo.Check.Design.MissingIdentity, []},
    {AshCredo.Check.Design.MissingPrimaryAction, []},
    {AshCredo.Check.Design.MissingTimestamps, []},
    {AshCredo.Check.Readability.ActionMissingDescription, []},
    {AshCredo.Check.Readability.BelongsToMissingAllowNil, []},
    {AshCredo.Check.Readability.CalculationMissingAllowNil, []}
  ]
}
```

### Configurable parameters

The following checks accept custom parameters:

| Check | Parameter | Default | Description |
|---|---|---|---|
| `Warning.AuthorizeFalse` | `include_non_ash_calls` | `true` | When `false`, only checks Ash API calls and action DSL definitions |
| `Warning.AuthorizeFalse` | `excluded_paths` | `[~r"/test/", "test"]` | Paths or regexes to skip. Binary entries match as path segments or full file paths. Defaults to test directories, where `authorize?: false` is typically intentional |
| `Warning.MissingAuthorizer` | `excluded_resources` | `[]` | Resources to skip. Module entries match exactly; `Regex` entries (e.g. `~r/\.Version$/`) match against the module name as `inspect/1` prints it. Use it for resources that are open on purpose |
| `Warning.MissingAuthorizer` | `excluded_paths` | `[~r"/test/", "test"]` | Paths or regexes for domain files to skip. Binary entries match as path segments or full file paths. Defaults to test directories, where resources without an authorizer are common |
| `Warning.MissingMacroDirective` | `macro_modules` | `[Ash.Query, Ash.Expr]` | Modules whose qualified macro calls the check validates. Macros are read from `module.__info__(:macros)` and matched by name and arity, including piped arguments |
| `Warning.RepoCallInResource` | `flagged_functions` | `~w(query query! query_many query_many! insert_all update_all delete_all)a` | Repo functions to flag. Add `:insert`/`:update`/`:delete` to also flag single-record Ecto writes, or `:all`/`:one`/`:get`/`:get_by`/`:exists?`/`:aggregate` to flag reads. `Repo.transaction` is deliberately absent: wrapping Ash calls in a manual transaction is transaction control, not a bypass |
| `Warning.RepoCallInResource` | `repo_names` | `[:Repo]` | Last name segments to treat as Ecto repos. Atom entries match exactly; `Regex` entries (e.g. `~r/Repo$/`) match against the segment. Aliases are resolved first, so the match is on the real module name. `Ecto.Adapters.SQL` is always checked, independent of this list |
| `Warning.RepoCallInResource` | `excluded_paths` | `[~r"/test/", "test"]` | Paths or regexes to skip. Binary entries match as path segments or full file paths. Defaults to test directories, where repo calls in fixture modules are intentional |
| `Warning.SensitiveAttributeExposed` | `sensitive_names` | `~w(password hashed_password password_hash password_digest token access_token secret client_secret totp_secret api_key private_key ssn)a` | Attribute names to flag when not marked `sensitive?: true`. Atom entries match exactly; `Regex` entries (e.g. `~r/_token$/`) match against the attribute name |
| `Warning.SensitiveAttributeExposed` | `excluded_paths` | `[~r"/test/", "test"]` | Paths or regexes to skip. Binary entries match as path segments or full file paths. Defaults to test directories, where fake sensitive attributes are common in test resources |
| `Warning.SensitiveFieldInAccept` | `dangerous_fields` | `~w(is_admin admin permissions api_key secret_key)a` | Field names to flag when found in `accept` lists |
| `Warning.SensitiveFieldInAccept` | `excluded_paths` | `[~r"/test/", "test"]` | Paths or regexes to skip. Binary entries match as path segments or full file paths. Defaults to test directories, where accepting these fields is often intentional |
| `Warning.WildcardAcceptOnAction` | `excluded_paths` | `[~r"/test/", "test"]` | Paths or regexes to skip. Binary entries match as path segments or full file paths. Defaults to test directories, where `accept :*` is often intentional |
| `Refactor.DirectiveInFunctionBody` | `directive_modules` | `[Ash.Query, Ash.Expr]` | Modules whose `require`/`import`/`alias` must live at module level. Add any other macro module your team treats the same way |
| `Refactor.LargeResource` | `max_lines` | `400` | Maximum line count before the check triggers |
| `Refactor.RaisingCall` | `excluded_functions` | `[]` | `{module, :fun!}` tuples to allow without flagging. Bang-only APIs (those with no non-bang counterpart) are detected dynamically by probing `module.__info__(:functions)`, so no curated allowlist is needed. This option only exists for cases where you want to silence a real bang/non-bang pair |
| `Refactor.RaisingCall` | `excluded_paths` | `[~r"/test/", "test"]` | Paths or regexes to skip. Binary entries match as path segments (`"test"` excludes any file under a `test/` directory) or as full file paths (`"priv/seeds.exs"` excludes that file). Defaults to test directories, where bang versions are idiomatic |
| `Refactor.RaisingCall` | `flag_bang_only_apis` | `false` | When `true`, also flags bangs whose non-bang counterpart doesn't exist (e.g. `Ash.stream!`, `Ash.Seed.seed!`) with a generic "ensure failures are properly handled" message. Defaults to `false` since the suggested non-bang twin wouldn't exist for these calls; opt in only if your team policy is "no bare bang calls anywhere" |
| `Refactor.UseCodeInterface` | `enforce_code_interface_in_domain` | `true` | See [Adapting UseCodeInterface](#adapting-usecodeinterface-to-your-teams-conventions) below |
| `Refactor.UseCodeInterface` | `enforce_code_interface_outside_domain` | `true` | See [Adapting UseCodeInterface](#adapting-usecodeinterface-to-your-teams-conventions) below |
| `Refactor.UseCodeInterface` | `excluded_paths` | `[~r"/test/", "test"]` | Paths or regexes to skip. Binary entries match as path segments or full file paths. Defaults to test directories, where raw `Ash.*` calls are idiomatic setup code |
| `Refactor.UseCodeInterface` | `prefer_interface_scope` | `:auto` | See [Adapting UseCodeInterface](#adapting-usecodeinterface-to-your-teams-conventions) below |
| `Design.MissingCodeInterface` | `excluded_actions` | `[]` | List of `"Module.action_name"` strings whose missing interface should be suppressed (e.g. `AshAuthentication`-generated actions) |
| `Design.MissingIdentity` | `identity_candidates` | `~w(email username slug handle phone)a` | Attribute names to suggest adding identities for |

### Adapting `UseCodeInterface` to your team's conventions

`UseCodeInterface` accepts params that map to common code-interface
philosophies. The two `enforce_*` flags decide which call sites the check
fires on; `prefer_interface_scope` decides which interface the suggestion
points at. They compose freely.

```elixir
# Default: an in-domain caller gets the resource interface.
# An outside-domain caller gets the domain interface.
{AshCredo.Check.Refactor.UseCodeInterface, []},

# Opinion A: raw Ash.* calls are OK when the caller is in the resource's
# domain (e.g. inside a Change / Preparation / Validation module). Only
# flag callers from outside the domain.
{AshCredo.Check.Refactor.UseCodeInterface,
 [enforce_code_interface_in_domain: false]},

# Opinion B: code interfaces are only defined on resources. Never suggest
# reaching for a domain-level interface, regardless of the call site.
{AshCredo.Check.Refactor.UseCodeInterface,
 [prefer_interface_scope: :resource]},

# Opinion C: the inverse of Opinion A. Strict inside the domain (changes,
# preparations, validations, sibling resources must use code interfaces),
# but permissive outside (controllers, LiveViews, workers can call Ash.*
# directly without a nag). Useful for incremental adoption: enforce the
# pattern in the resource layer first, clean up the web layer later.
{AshCredo.Check.Refactor.UseCodeInterface,
 [enforce_code_interface_outside_domain: false]},

# Opinion A + B: allow same-domain raw calls AND always direct the rest
# at the resource-level interface.
{AshCredo.Check.Refactor.UseCodeInterface,
 [enforce_code_interface_in_domain: false, prefer_interface_scope: :resource]},
```

- **`enforce_code_interface_in_domain`** (default `true`). When `false`, the
  check leaves callers that share a domain with the resource alone
  (Opinion A).
- **`enforce_code_interface_outside_domain`** (default `true`). When `false`,
  the check silences every case where the caller isn't confirmed to be in the
  resource's domain: a different domain, a plain controller or LiveView, a
  domainless resource, or a `:not_loadable` resource (Opinion C).
- **`prefer_interface_scope`** (`:auto | :resource | :domain`, default
  `:auto`). Overrides which interface the check points at. `:auto` follows
  the in-domain/outside-domain heuristic; `:resource` always suggests a
  resource-level function (Opinion B); `:domain` always suggests a
  domain-level function.

Setting both `enforce_*` flags to `false` effectively disables the check
for loadable resources. In this configuration `prefer_interface_scope`
becomes inert, since no suggestion path fires, so combining Opinions
A + B + C is observationally identical to A + C alone.

## Contributing

1. [Fork](https://github.com/leonqadirie/ash_credo/fork) the repository
2. Create your feature branch (`git switch -c my-new-check`)
3. Apply formatting and make sure tests and lints pass (`mix format`, `mix test`, `mix lint`)
4. Commit your changes
5. Open a pull request. PR titles must follow the [Conventional Commits](https://www.conventionalcommits.org) format (e.g. `feat: add check for XY`, `fix: handle XY edge case`)

### Benchmarking

The Benchee suites in `bench/` run under `MIX_ENV=test`, which compiles the fixture resources the compiled checks introspect. To compare a branch against `main`, run them on both and let Benchee load the saved results:

```sh
git switch main && task bench
git switch my-branch && BENCH_COMPARE=1 task bench
```

`task bench:quick` runs a shorter pass, and `task bench -- walks` runs a single suite. `BENCH_CHECKS=RaisingCall,UnknownAction task bench -- checks` times only the named checks, on every input. Results go to `tmp/bench/` (quick runs to `tmp/bench/quick/`, compared only with each other), tagged with the branch name, or `git describe` output on a detached HEAD (override with `BENCH_TAG`). Run both sides on an idle machine on AC power; reduction counts vary less between runs than wall-clock times.

### Mutation testing

`task test:mutation` runs [Mutare](https://hexdocs.pm/mutare), which compiles every mutant into the code once, runs only the tests that cover each mutant, and reports each mutant the tests fail to catch. `.mutare.exs` holds the settings, including the CI gates: a mutation score of at least 80% and no mutants that no test covers. On pull requests, CI runs it with `--since origin/main`, which mutates only the lines the PR changes. `task test:mutation CHECK=missing_timestamps` narrows the run to one check. Pass Mutare options after `--`, e.g. `task test:mutation -- --since origin/main --no-keep-sandbox --fail-on-poisoned` reproduces the CI run. Mark a mutant that cannot change behavior with a `# mutare:ignore[family] reason` comment; `mix help mutare` documents the syntax.

## License

MIT, see [LICENSE](LICENSE) for details.
