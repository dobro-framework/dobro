# Dobro Runtime

OTP infrastructure for executing commands against aggregate instances, persisting changes, and delivering domain and integration events to their handlers.

This package provides **concurrency control** for identified aggregates and **event delivery** through pluggable outboxes and transports. It complements `dobro_cqrs` — which defines what commands do — with process-based execution and asynchronous delivery.

## Requirements

- Elixir ~> 1.14
- Postgres 13 or later (the Postgres outbox orders by transaction id)
- Phoenix PubSub ~> 2.1
- [dobro_cqrs](https://hexdocs.pm/dobro_cqrs), [dobro_ecto](https://hexdocs.pm/dobro_ecto), and their dependencies ~> 0.1

## Installation

```elixir
def deps do
  [
    {:dobro_runtime, "~> 0.1.0"},
    {:dobro_cqrs, "~> 0.1.0"},
    {:dobro_ecto, "~> 0.1.0"}
  ]
end
```

The event tables come from `Dobro.Ecto.Migrations.Events`:

```elixir
defmodule MyApp.Repo.Migrations.AddDobroEvents do
  use Ecto.Migration

  def up, do: Dobro.Ecto.Migrations.Events.up(version: 2)
  def down, do: Dobro.Ecto.Migrations.Events.down(version: 0)
end
```

## Configuration

```elixir
config :dobro_runtime,
  pubsub: MyApp.PubSub,
  actor_lock: {Dobro.Runtime.ActorLock.None, []},
  actor_registry: {Dobro.Runtime.ActorRegistry.Local, []},
  domain_events: [
    outbox: {:postgres, retention: :timer.hours(24 * 7)},
    transport: {:postgres, concurrency: 1},
    inbox: :none,
    dead_letters: {:postgres, retention: :timer.hours(24 * 90)},
    prune_interval: :timer.hours(1)
  ],
  integration_events: [
    outbox: {:postgres, retention: :timer.hours(24 * 30)},
    transport: {:postgres, concurrency: 1},
    inbox: :none,
    dead_letters: {:postgres, retention: :timer.hours(24 * 90)},
    prune_interval: :timer.hours(1)
  ]

config :dobro_cqrs,
  execution_strategy: :actor_when_identified,
  persistence_strategy: :stateful,
  event_delivery_strategy: :outbox
```

Each log (domain events, integration events) is configured on its own, and **every key is required**; a missing key raises at boot, naming it.

| Key | Port | Built in |
|-----|------|----------|
| `outbox` | `Dobro.Runtime.Outbox` — where staged events are stored | `{:postgres, retention: ms}` |
| `transport` | `Dobro.Runtime.Transport` — how events reach handlers | `{:postgres, concurrency: 1}` (`mode: :manual` for tests) |
| `inbox` | `Dobro.Runtime.Inbox` — handled event ids, for transports that can deliver twice | `:none`, `{:postgres, retention: ms}` |
| `dead_letters` | `Dobro.Runtime.DeadLetters` — events a handler kept failing | `{:postgres, retention: ms}` |
| `prune_interval` | How often the outbox, inbox and dead letters are pruned | milliseconds |

`event_delivery_strategy` decides **whether** a command stages its domain events (`:outbox` or `:none`); the domain outbox decides **where**. Broker transports (`:kafka`, `:sqs`) come from their own packages and raise "requires dobro_kafka" when the package is missing.

Telemetry: `[:dobro, :events, :lag]` (`%{lag_ms: n}` per delivered batch) and `[:dobro, :events, :prune]` (`%{outbox: n, inbox: n, dead_letters: n}`).

### Delivery guarantees

- Events are delivered in order per subscription (the core transport keeps total order; later transports keep order per `partition_key`).
- A `:with_work` handler (the default) runs in a transaction with the cursor move, so its writes apply exactly once. The cursor move is a compare-and-set: a delivery that loses a race rolls back.
- `:after_success` handlers are delivered at least once.
- A failing (or raising) handler is retried; after five failures the event goes to the dead letters and later events flow.

### Commit order and lag

The Postgres outbox reads rows in `(transaction id, position)` order and only from transactions that have finished, so an event whose transaction commits late is never skipped. The cost: any older transaction that has written something, on the whole Postgres server, holds delivery back until it ends. Set `idle_in_transaction_session_timeout`, watch `[:dobro, :events, :lag]`, and see `Dobro.Runtime.Events.oldest_write_transaction/0`.

### New handlers and retention

A handler that has never run starts at the **end** of the outbox. `start: :retained` replays what the outbox still holds instead. The outbox keeps rows only for its `retention`: it is a window for debugging and replay, not a history. A projection that needs full history rebuilds from the aggregates or the event store.

### Clustering / multi-node

Aggregate actors keep state in memory. On multiple nodes you must run **at most one actor per identity** cluster-wide.

| Config | Single-node / test | Multi-node cluster |
|--------|--------------------|--------------------|
| `actor_lock` | `{ActorLock.None, []}` | `{ActorLock.Postgres, []}` |
| Host BEAM cluster | not required | DNSCluster / libcluster (app responsibility) |

Event pollers take `ActorLock` per poll, so with `ActorLock.Postgres` one node delivers each subscription at a time. Their compare-and-set cursors keep `:with_work` effects exactly-once even without the lock, for example while a rolling deploy runs two releases.

`ActorLock.Postgres` uses session advisory locks plus an `actor_leases` table for cross-node `whereis`. It needs a **dedicated Postgrex connection** — not PgBouncer/RDS Proxy in transaction pooling mode.

Optimistic concurrency: stateful updates use the aggregate `version` field; event-sourced appends use `event.version` as `event_number` and map unique violations to `:concurrent_modification`. A stateful aggregate declaring `event_store: true` does both: its row and its events are written in one transaction, so a conflict on either saves nothing.

## Supervision tree

Add these children to your application supervisor, after the repo and the PubSub:

```elixir
children =
  [
    {Registry, keys: :unique, name: Dobro.Runtime.Registry}
  ] ++
    Dobro.Runtime.ActorLock.child_specs() ++
    [
      {Dobro.Runtime.AggregateSupervisor, name: Dobro.Runtime.AggregateSupervisor},
      Dobro.Runtime.Events.Supervisor
    ]
```

| Process | Role |
|---------|------|
| `Registry` | Lookup aggregate actors and event pollers by stable term keys |
| `ActorLock` children | Optional Postgres lock connection + lock server |
| `AggregateSupervisor` | DynamicSupervisor that starts aggregate GenServers on demand |
| `Events.Supervisor` | Per log: creates missing cursors, runs the transport (the outbox listener and one poller per subscription), and the pruner |

## How it works

### Identified commands (aggregate actors)

When a command handler targets an aggregate with a resolved identity:

1. **`AggregateSupervisor`** starts or finds a GenServer for `(aggregate_module, tenant, identity)`.
2. The **`AggregateActor`** serialises concurrent requests, loads the aggregate, runs the domain function, and commits via `Dobro.App.Command.Commit`.
3. Configured **persistence** and **event delivery** strategies run inside the actor (stateful write, event store append, or both for a stateful aggregate with `event_store: true`, and outbox staging in the same transaction).
4. The **transport** delivers the staged events to the registered handlers.

This ensures that two concurrent updates to the same aggregate instance are processed sequentially, preventing lost updates.

### Stateless commands (inline fallback)

Commands without an identity use `ExecutionStrategy.Inline` — the same in-process path used when runtime is not configured. No actor is started.

### Event delivery flow

```
AggregateActor
  → Command.Commit
  → PersistenceStrategy (stateful, event-sourced, or stateful + event store)
  → EventDeliveryStrategy.Outbox → Outbox.stage (same transaction)
  → pg_notify on commit → OutboxListener
  → Transport.Postgres poller (per handler and stream)
  → Delivery.run → handler.handle(event) + cursor move (one transaction)
```

Stream names come from `AggregateModule.__stream_name__/0`: declared with `stream:` on the aggregate (`"catalogue.category"`), or the module's name with `_events` until it is (`Dobro.Domain.Names`). Event handlers declare which stream they read via `Dobro.App.EventHandler`. Integration publishers are domain handlers that stage integration events (`Dobro.Integration.publish/1`), which `Dobro.App.IntegrationEventHandler`s receive by routing-key pattern.

## Event handlers

Define a handler module and register it as a `Dobro.Ports.EventHandler` adapter:

```elixir
defmodule MyApp.OnCategoryRenamed do
  use Dobro.App.EventHandler,
    stream_name: MyApp.Category.__stream_name__()

  def handle(%MyApp.CategoryEvents.CategoryRenamed{payload: %{id: id}}) do
    MyApp.UpdatePathsJob.new(%{category_id: id}) |> Oban.insert()
    :ok
  end
end
```

Options: `start: :end | :retained` (where a new handler begins) and `concurrency:` (reserved for sharded delivery, which will keep order only per partition; the core transport supports only `1`).

Register the handler in your adapter registry; `Events.Supervisor` starts its poller at boot. In tests, use `transport: {:postgres, concurrency: 1, mode: :manual}`, call `Dobro.Runtime.Events.init_cursors/0` in setup before writing, and `Dobro.Runtime.Events.drain_all/0` to deliver.

## Runtime strategy modules

| Module | Role |
|--------|------|
| `Dobro.Runtime.Command.ExecutionStrategy.Actor` | Actor-based execution for identified commands |
| `Dobro.Runtime.Command.EventDeliveryStrategy.Outbox` | Stages domain events in the configured outbox |
| `Dobro.Runtime.Persistence` | Aggregate load (WriteRepo or event replay) |

## Main modules

| Module | Role |
|--------|------|
| `Dobro.Runtime.AggregateActor` | GenServer per aggregate instance |
| `Dobro.Runtime.AggregateSupervisor` | Dynamic supervisor for actors |
| `Dobro.Runtime.Events` | Events config, subscriptions, cursors, drain and prune |
| `Dobro.Runtime.Events.Supervisor` | Supervises event delivery and pruning |
| `Dobro.Runtime.Outbox` / `.Postgres` | Outbox port; Postgres outbox with commit-safe reads |
| `Dobro.Runtime.Transport` / `.Postgres` | Transport port; serial Postgres transport |
| `Dobro.Runtime.Inbox` / `.None` / `.Postgres` | Inbox port |
| `Dobro.Runtime.DeadLetters` / `.Postgres` | Dead-letter port |
| `Dobro.Runtime.Delivery` | One handler invocation in its ack mode |
| `Dobro.Runtime.OutboxListener` | `LISTEN` connection that wakes pollers on commit |

## Related packages

- [dobro_cqrs](https://hexdocs.pm/dobro_cqrs) — defines commands, handlers, and APIs consumed by runtime
- [dobro_ecto](https://hexdocs.pm/dobro_ecto) — write repos, event table migrations and shared persistence logic
- [dobro_domain](https://hexdocs.pm/dobro_domain) — event handler macro and domain events

## License

MIT
