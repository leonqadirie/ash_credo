# Roadmap

Work from two reviews of commit `e40a540`: the
[first review](https://ampcode.com/threads/T-01a29af7-45f0-74b7-bb76-6a335c3ed10c)
(10 findings) and the
[second opinion](https://ampcode.com/threads/T-01a29b03-dbd4-742f-9035-a6cdfbc2940d).
Numbers refer to the first review, letters to problems only the second one found.

## Steps

- [x] 1: `RaisingCall` no longer crashes on `__MODULE__.Post.fun!()`
- [x] A: `UseCodeInterface` keeps the not-found behavior of `Ash.get`/`Ash.get!`
- [x] B: `AuthorizerWithoutPolicies` counts domain policies
- [x] 10a: read policies through `policies/2`, which every Ash 3 version has
- [x] 8: drop the Kernel import tables from cached call contexts
- [x] 3 + 9c: `PinnedTimeInExpression` finds nested time calls; both time checks see file-level aliases
- [x] 2: eight DSL checks also scan resource fragments
- [x] 9b: `OverlyPermissivePolicy` knows every always-true check
- [x] 4: reverted, see Decisions (call scanner respects shadowing and resolves a binding where it is assigned)
- [x] 5 + C: literal resources and `resource:` in bulk calls, with safe interface advice
- [x] D: no interface advice for an action of the wrong type
- [x] 6: `UnknownAction` checks `action:` on create, update and destroy
- [x] 7: `UnknownAction` reports resources it cannot load
- [x] 9a: remove helpers without callers
- [x] 10b: CI job with an old Ash version
- [x] Final full test, lint and mutation run
- [x] Reset the shared cache after each test that uses it, so test order does not matter
- [x] Compare with `e40a540` on ten open-source Ash apps
  - [x] Keep only the origin of a bound value in cached call contexts (reverted with 4)
  - [x] No interface advice for streams in bulk updates and destroys
  - [x] Read the module metadata once for resource and fragment contexts

## Decisions

- 6: `UnknownAction` only. `UseCodeInterface` ignores the new write sites.
- 7: only for calls that name an action, once per module and run, and never in `.exs` files,
  whose resources `mix compile` does not build.
- 9a: removed. The modules are hidden from hexdocs.
- 10b: Ash 3.5.43 runs the whole suite. The fixtures do not compile on 3.5.0, and on 3.0.16
  they need `policy_group`, which it lacks.
- 4: reverted. On 29,600 `Ash.*` calls in 13 apps, scoped tracing changed no result, so real
  code did not justify its complexity. Known limits again: a shadowed or destructured name
  keeps the outer origin, and a variable rebound from itself (`q = Ash.Query.limit(q, 1)`)
  has none. The bulk and stream advice (5 + C) works without it.

## Left out

- `UseCodeInterface` advice for `Ash.create`/`update`/`destroy` with `action:`: needs proof per
  interface shape that the call keeps its behavior.
- `action:` on aggregates such as `Ash.count`: they have their own action selection rules.
- `default_accept` in one fragment that an action in another inherits: the source of one file
  does not show it.
- A diagnostic for an existing action of the wrong type (`Ash.read!(Post, action: :archive)`):
  a new rule, not a fix.
