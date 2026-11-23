# [AGENTS.md](http://AGENTS.md)

Dobro is a framework. Changes here stay general: no Application specific column names, no Oban, no host-app modules.

## Model

Domain code does not import Ecto, HTTP, or PubSub. State changes are events: `add_event`, then `apply_changes` / `defapply`. Do not add a second way to mutate an aggregate.

Ports are how application code reaches infrastructure. A new capability gets a port, an adapter, and a registry entry.

## Identity, tenancy, mappings

Aggregate identity is the `identity do` block. The macro injects those fields. Callers do not redeclare them on `state`. `load :optional` is declared on the command. The default is `load :required`.

Do not add command or query scope modes; there is no `scope` macro. Tenancy is `%TenantContext{}` or `%GlobalContext{}` on the execution context. `Dobro.App.Api.Middleware.Tenant` checks that against the route's surfaces. `Dobro.App.ScopePolicy` checks it against the repo's `scopes` and `tenant_strategy`. A nil tenant is not a stand-in for global.

Every repo declares `tenant_strategy:`: `:tenant_id`, `:schema`, or `:none` for a global table.

## Authorization

Every route and subscription declares `policy:` or `policies:`. A subscription's topic carries the subscriber's tenant (`Dobro.App.Api.authorize_subscription/4`), so publishers build topics with `Dobro.App.Api.publish_topics/5`, never by hand.

A route called inside an authorized route, by the same actor, skips its own authorization (a task reading its list items). An `:authenticated` route does not grant that. Calls the caller did not choose, such as an AI model's tool calls, run through `Dobro.App.Api.Middleware.Auth.top_level/1`, so they are checked against the user's own grants.

Write-repo mappings are generic field and association mappings. A missing link-table or preload behaviour is a WriteRepo feature, not something each app overrides by replacing repo functions.

## Transports and events

Enums, commands, and queries are defined in the application layer. GraphQL, and later REST or a CLI, project them. Transport details do not go in the domain.

GraphQL route surfaces are additive. A module-level `surfaces:` list applies to every route, and a route's own `surfaces:` are appended. With no module list, each route opts itself in. A route with `internal: true` is on no surface: other contexts call it in-process (a specification asking whether a tenant has templates), and no schema or AI catalog lists it.

Integration events are a pluggable bus. Subscribers do not know the backing store. Dobro does not depend on Oban. The host application chooses the job runner.

A handler's `emit/3` adds a response signal for the caller (such as a sign-in for the web layer to turn into a cookie). Signals are not domain events: they are not versioned, stored or published, so never use them for a state change.

Domain event streams stay per aggregate. Integration topics stay per bounded context. `wait_for: wait_for_projection(...)` is for a response that reads that projection immediately. It is not how later screens stay up to date.

## Formatting

A new DSL macro goes in its package's `.formatter.exs` `locals_without_parens`, which the package exports. Host apps list the packages in `import_deps`; they do not copy the list.