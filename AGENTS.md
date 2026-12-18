# [AGENTS.md](http://AGENTS.md)

Dobro is a framework. Changes here stay general: no Application specific column names, no Oban, no host-app modules.

## Model

Domain code does not import Ecto, HTTP, or PubSub. State changes are events: `add_event`, then `apply_changes` / `defapply`. Do not add a second way to mutate an aggregate.

A oneof names its members by the value that tells them apart: keyword `types:` (`[coffin: CoffinProvision]`), with `tag:` for a `OneOf` whose members carry that field, or `by:` for a `OneOfBy`. Dobro generates `resolve/1` and `discr/1` from it. Fields every member has are declared once in the oneof's `shared` block, and each member receives them with `implements:`. An app does not hand-write a tag lookup, a discriminator for a tag, or a map from a domain member to its contract twin.

Ports are how application code reaches infrastructure. A new capability gets a port, an adapter, and a registry entry.

## Identity, tenancy, mappings

Aggregate identity is the `identity do` block. The macro injects those fields. Callers do not redeclare them on `state`. Whether a command needs its aggregate is the aggregate function's arities: `fun/1` creates when there is none, `fun/2` updates one that exists; a command on a missing aggregate with no `fun/1` is `not_found`, and a create-only function (no `fun/2`) on an existing id is `already_exists`. `defapply` hydrates the identity fields the payload carries, so a replay from the first event restores the aggregate's identity without listing it.

An aggregate's stream name and an event's name are stored for the life of the data, so they are declared apart from the module and required: `use Dobro.Domain.Aggregate, stream: "funeral_planning.case"`, `use Dobro.Domain.EventDefinition, namespace: "funeral_planning"` (events named `funeral_planning.case_created`), `name:` on a `defevent` that must keep an old name. An aggregate or events module without its name, or two events of one module with one name, does not compile; two modules with one name fail `Dobro.Domain.Names.verify!/0`, which an application calls at boot and in its suite. A name is never computed from a module at run time; `Dobro.Domain.Names` finds the module behind a stored name. A stored name's spelling changes only by a versioned migration (`Dobro.Ecto.Migrations.Events`, `EventStore`), never by hand.

An app's own tables use uuid keys (`:uuid`); integer `:id` is for records owned elsewhere. Every UUID Dobro or an app creates is a v7: `Dobro.Domain.Id.generate/0`, or Ecto's `autogenerate: [version: 7]` for a row with no domain identity. Never a v4 (`Ecto.UUID.generate()`, `gen_random_uuid()`). An aggregate declares its identity as `:uuid` with no generation; the create command generates it, `identity do field :id, :uuid, generate: {Dobro.Domain.Id, :generate} end`, so the command arrives identified and runs in that aggregate's actor. `EventEnrichment.stamp_identity` puts the id on the new aggregate and enrichment on its events. A create-only aggregate function has no `/2`, so a create on an existing id is refused (`already_exists`). Update commands never generate. Child entities are numbered by their aggregate when it builds the event, after its preconditions, with `Dobro.Domain.Entity.numbered/1` (and copied with `copied/1`, which gives every one a new id). Identity columns have no database default. A value object never carries an id.

The rule covers ids, not ordering columns. The outbox `position`, stream and aggregate versions, association `position`, and cursor and sequence columns stay integers with their own meaning. Never order by an id, even a time-ordered one: order by the column that means the order; an id may only be a sort's last tie-break.

Do not add command or query scope modes; there is no `scope` macro. Tenancy is `%TenantContext{}` or `%GlobalContext{}` on the execution context. `Dobro.App.Api.Middleware.Tenant` checks that against the route's surfaces. `Dobro.App.ScopePolicy` checks it against the repo's `scopes` and `tenant_strategy`. A nil tenant is not a stand-in for global.

Every repo declares `tenant_strategy:`: `:tenant_id`, `:schema`, or `:none` for a global table.

Tenancy is a partition of the context, never domain state: no aggregate state, contract or event payload carries `tenant_id`. The write repo stamps and keeps it on the row (or sets the schema), the event carries it in `metadata.tenant_id` (nil under a global context), the event store partitions the stream by it, and a projector stamps its read model from the metadata. A shared record's owner is read from its row.

An event is `id` + `version` + `metadata` + `payload`. `metadata` (`Dobro.Domain.Messages.EventMetadata`) is the envelope: correlation, causation, tenant, the actor as plain `{type, id, name}` data, and `occurred_at`, set by `Commit` on every event. A payload field is domain state: nothing is stamped into a payload, and an author or time belongs there only when it is a fact of the domain (a note's author), never because a command was run. Dobro has no notion of an "author": the application interprets `actor.type`. Work done on behalf of an event (a handler's command, a job's) runs with a context caused by it (`ExecutionContext.reacting_to(event)`: the system in the event's tenant; or `caused_by(context, event)` on any context), so its events carry the event's correlation and name it as their causation instead of starting a new correlation. An integration event carries its domain event's `correlation_id` beside its `causation_id` for the same reason.

A query handler's `call` reads only what the request selected (its GraphQL fields), preloads included. A handler that computes its result from the row, rather than returning it, passes `selection: :all`, or the fields it needs may not be read.

A selection is part of the request, not the context. A route takes the selection off the context it is called with and puts it on its query (`query.__meta__`, read with `Dobro.App.Query.selection/1`); the context its handler gets has none. So a handler that passes its context on (to another context's API) never narrows that call, and does not clear the selection itself. A command drops it, keeping it only for its `returning:` query. A caller that wants an inner read narrowed says so: `ExecutionContext.selecting(context, [:kind, :name])`, selecting every field it then uses. Narrow only reads that are heavy unless narrowed (lists, preloads); a one-row lookup reads whole. A handler that builds its own read context takes the selection from its query, not its context.

## Authorization

Every route and subscription declares `policy:`: one action, or a list of which any passes (`policy: [:read, :manage]`). A subscription's topic carries the subscriber's tenant (`Dobro.App.Api.authorize_subscription/4`), so publishers build topics with `Dobro.App.Api.publish_topics/5`, never by hand.

A route called inside an authorized route, by the same actor, skips its own authorization (a task reading its list items). An `:authenticated` route does not grant that. Calls the caller did not choose, such as an AI model's tool calls, run through `Dobro.App.Api.Middleware.Auth.top_level/1`, so they are checked against the user's own grants.

Write-repo mappings are generic field and association mappings. A missing link-table or preload behaviour is a WriteRepo feature, not something each app overrides by replacing repo functions.

## Transports and events

Enums, commands, and queries are defined in the application layer. GraphQL, and later REST or a CLI, project them. Transport details do not go in the domain.

A module-level `surfaces:` list is the default for its routes and subscriptions. One that lists its own `surfaces:` is on exactly those, so it repeats any of the module's it still needs. `surfaces: []` puts a route on none: other contexts call it in-process (a specification asking whether a tenant has templates), and no schema or AI catalog lists it.

Integration events are a pluggable bus. Subscribers do not know the backing store. Dobro does not depend on Oban. The host application chooses the job runner.

Event delivery goes through four ports, configured per log (`config :dobro_runtime, :domain_events` and `:integration_events`), and every key is required: `outbox`, `transport`, `inbox`, `dead_letters`, `prune_interval`. A new store or transport is a new adapter for one of them, never a special case beside them. `event_delivery_strategy` only says whether a command stages its events (`:outbox` or `:none`); the outbox says where. Stores that keep rows take a `retention`; one pruner per log prunes them.

The Postgres outbox reads in `(xid, position)` order, only from finished transactions. Never read the outboxes by `inserted_at` or by sequence alone: a late commit would be skipped. Cursor moves are compare-and-set, in the handler's transaction. A transport that can deliver an event twice needs an inbox for `:with_work` handlers.

A projector's `{:error, reason}` keeps nothing: its update rolls back with its projection version, so delivery runs the event again and dead-letters it after its failures. Only an event already seen counts as done. A projector reports a failure this way rather than rescuing it into a partial read model.

A new handler starts at the end of the outbox (`start: :end`); `start: :retained` replays what is kept. The outbox is a replay window, not a history: a projection that needs full history rebuilds from the aggregates or the event store. `concurrency:` is reserved for sharded delivery, which keeps order only per partition; the core transport supports `1`.

`persistence_strategy` says where an aggregate's state comes from (`:stateful` its row, `:event_sourced` its replayed events); `event_store: true` says its events are journaled in the event store. Both are declared on `use Dobro.Domain.Aggregate` and resolved between the handler's options and the application config. `:event_sourced` implies the journal; a stateful aggregate that journals saves its row and appends its events in one transaction, under the stream event sourcing reads (`EventStore.aggregate_stream_id/2`, from the identity fields), so the move to event sourcing is one word. Never add a third strategy for "both": the journal is a flag, not a source of truth.

What must not be kept for the life of the data (a password hash, an invitation token) is typed `Dobro.Domain.Secret`, on the event payload and on the contracts and state that carry it: a single-value value object whose DTO is its value (the row, the outbox, the handlers) and whose journal form (`Dobro.App.DataTransfer.Journal`) is nil, at any depth, and which does not print. The stream still records the event. A type that the event store must keep differently implements `Journal`; never keep an aggregate out of the journal for a field, add a storage option to `field`, or strip a payload by hand before appending. An event that carries a secret belongs to a stateful aggregate; an event-sourced one refuses it. A password a command takes is a `Secret` too, so a crash report or a log of the command does not show it. GraphQL projects a single-value value object as its value's type (a `Secret` or an email address is a `String`), and a `Secret` only as an input: one in a result or a subscription does not compile.

A handler's `emit/3` adds a response signal for the caller (such as a sign-in for the web layer to turn into a cookie). Signals are not domain events: they are not versioned, stored or published, so never use them for a state change.

Domain event streams stay per aggregate. Integration topics stay per bounded context. `wait_for: wait_for_projection(...)` is for a response that reads that projection immediately. It is not how later screens stay up to date. Its timeout is non-fatal by default (`on_timeout: :pending`): the command is saved, the result carries the notice `:projection_pending`, and a `returning:` read that finds nothing gives `nil`. Use `on_timeout: :error` only for a caller that cannot cope with that; it returns `:projection_timeout`, never a generic failure.

## DSL naming

A macro that defines a module or a function is `def`-prefixed, as Elixir's own are (`defdelegate`, `defguard`). One that defines a module takes the module's name first, so each definition is a module an editor and a search can find: `defcontract`, `defevent`, `defenum`, `defcommand`, `defcommand_handler`, `defquery`, `defquery_handler`, `defread`, `defspecification`. One that defines a function is named after it or takes its head: `defapply Event` is a clause of `apply/2` beside hand-written `def apply` clauses, and `definvariant name(state)` defines `name/1` and registers it. A macro that declares or registers something is not prefixed: `handle` (routing a command or query), `publish`, `enrich`, `invariant :name` (registering a function already defined). One word means one thing: an app query is `defquery`, a read repo's read is `defread`. A module that holds several definitions uses the macro, not `defmodule` with `use`.

A behaviour's callback whose body is the user's, and which nothing needs to register, is a plain `def` (`satisfied_by?/1`, an event handler's `handle/1`). A macro is for what Dobro registers or writes itself. Dobro adds a default clause only when it is real behaviour, as an event handler ignores the events it does not match; it never stands in for the user's callback with one that raises, so a missing callback is a compile warning, not a failure at run time.


## Formatting

A new DSL macro goes in its package's `.formatter.exs` `locals_without_parens`, which the package exports. Host apps list the packages in `import_deps`; they do not copy the list.