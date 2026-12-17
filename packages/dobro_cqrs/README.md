# Dobro CQRS

Application-layer patterns for commands, queries, handlers, scope validation, and public API definitions.

This package is the **application layer** of Dobro. It defines use cases — what callers can ask for — and delegates reads and writes to infrastructure ports. It does **not** contain Ecto queries; those live in `dobro_ecto` read repositories.

## Requirements

- Elixir ~> 1.14
- [dobro_ecto](https://hexdocs.pm/dobro_ecto) and its dependencies ~> 0.1
- [dobro_runtime](https://hexdocs.pm/dobro_runtime) ~> 0.1 — **optional**; required for commands with identity and for PubSub event broadcast

## Installation

### Minimal (synchronous commands, no PubSub)

```elixir
def deps do
  [
    {:dobro_cqrs, "~> 0.1.0"},
    {:dobro_ecto, "~> 0.1.0"}
  ]
end
```

### With aggregate actors and event delivery

```elixir
def deps do
  [
    {:dobro_cqrs, "~> 0.1.0"},
    {:dobro_ecto, "~> 0.1.0"},
    {:dobro_runtime, "~> 0.1.0"}
  ]
end
```

## Application vs infrastructure queries

Dobro has **two distinct query layers**. Confusing them is a common source of errors.

| Layer | Package | Macro | Defines | Example |
|-------|---------|-------|---------|---------|
| **Application query** | `dobro_cqrs` | `defquery` in `QueryDefinition` | Use-case input (scope, payload) exposed via API/GraphQL | `CategoryQueries.ListCategories` |
| **Infrastructure query** | `dobro_ecto` | `defread` in `ReadRepo` | Ecto SQL, joins, filterable/sortable fields | `CategoryReadRepo.list_categories/1` |

They connect through the **query handler**, which maps an application query to a **read repo function name**:

```elixir
# Application layer (this package)
defquery_handler Handler, repo: CategoryReadRepo do
  handle ListCategories, :list_categories   # ← repo function atom
end

# Infrastructure layer (dobro_ecto) — see dobro_ecto README
defread ListCategories, type: :list do
  # Ecto query definition ...
end
```

The handler passes the application query payload (as a plain map/DTO) as the first argument to the repo function. For list queries, filtering and pagination travel in a `Dobro.App.Types.Query` field on that payload.

### Query read path

```
API route / GraphQL field
  → Application query struct (QueryDefinition)
  → Query handler (QueryHandler)
      → scope validation (ScopePolicy vs read repo)
      → read repo function (infra adapter)
          → defread implementation (Ecto)
  → Result DTO
```

Commands follow a parallel write path through command handlers and write repos — see [Command execution flow](#command-execution-flow) below.

---

## Configuration

Command handling is configured through independent strategies:

| Key | Default | Role |
|-----|---------|------|
| `:execution_strategy` | `:actor_when_identified` | How aggregate functions run (`:inline`, `:actor`, …) |
| `:persistence_strategy` | `:stateful` | Where state comes from: the row (`:stateful`) or replayed events (`:event_sourced`) |
| `:event_store` | `false` | Whether a command's events are journaled in the event store; `:event_sourced` implies it |
| `:event_delivery_strategy` | `:none` | Whether a command stages its domain events (`:none`, `:outbox`) |

`persistence_strategy` and `event_store` are orthogonal. A stateful aggregate
that declares `use Dobro.Domain.Aggregate, persistence_strategy: :stateful,
event_store: true` saves its row and appends its events to the event store in
one transaction, under the stream the event-sourced strategy reads, so it
keeps its history and can move to `:event_sourced` by changing one word.

FM production configuration:

```elixir
config :dobro_cqrs,
  execution_strategy: :actor_when_identified,
  persistence_strategy: :stateful,
  event_delivery_strategy: :outbox
```

With `:outbox`, the configured domain outbox decides where events are staged
and how they are delivered: see `config :dobro_runtime, :domain_events` in the
`dobro_runtime` README.

Execution and event delivery take per-handler and per-handle overrides; persistence (`persistence_strategy`, `event_store`) is declared on the aggregate alone — see [Command Strategies RFC](command-strategies.html).

Commands that declare an **`identity`** block require `dobro_runtime` when using `:actor_when_identified` or `:actor`. Without runtime, handlers return a `:runtime_required` error.

---

## Commands

Commands represent write use cases. Define them in a `CommandDefinition` module:

```elixir
defmodule MyApp.Archive.App.CategoryCommands do
  use Dobro.App.CommandDefinition
  alias MyApp.Archive.Domain.Category

  defcontract CreateCategoryInput do
    field :tenant_id, :id
    field :parent_id, :id
    field :name, :string
    field :identifier, :string
  end

  defcontract UpdateCategoryInput do
    field :tenant_id, :id
    field :parent_id, :id
    field :name, :string
    field :identifier, :string
  end

  defcommand CreateCategory do
    payload CreateCategoryInput
  end

  defcommand UpdateCategory do
    identity do
      field :id, :id
    end

    payload UpdateCategoryInput
  end

  defcommand_handler Handler, aggregate: Category do
    handle CreateCategory, :create, contract: Category.Create
    handle UpdateCategory, :update, contract: Category.Update
  end
end
```

### Scope

A command or query runs in the request's scope: the tenant on its
`ExecutionContext` (for HTTP, the request's tenant), or global when there is
none. Commands and queries do not declare a scope, and never take a tenant in
their payload. A read repo declares the scopes it serves
(`scopes: [:global, :tenant]`), checked by `Dobro.App.ScopePolicy`.

### Identity

Commands targeting an existing aggregate declare an identity block:

```elixir
identity do
  field :id, :id
end
```

One field may be declared on one line: `identity :id, :id` (and `create_identity :id, :uuid, generate: …`).

Create commands omit identity and run synchronously. Update/delete commands with identity require `dobro_runtime` when using actor-based execution.

### Payload

Attach a typed input contract:

```elixir
payload CreateCategoryInput          # named contract module

payload do                           # inline payload
  field :email, :string, required: true
end
```

---

## Command handlers

Command handlers connect commands to aggregate functions. They can be defined inline in the same module as commands (as above) or in a separate module using `Dobro.App.CommandHandler`.

### Handler options

| Option | Purpose |
|--------|---------|
| `:contract` | Aggregate contract module for input casting |
| `:if` | Specifications that must pass before execution |
| `:identify` | Identity resolution — `:get`, `:get_by`, or custom function |
| `:transform_payload` | Reshape input before contract casting |
| `:transform_result` | Reshape the handler result |

### Command execution flow

```
Public API route
  → Command handler
  → Tenant resolution (the request's tenant, or global)
  → Contract casting
  → Specification checks (`if:`)
  → Identity resolution (if declared)
  → Execution strategy (inline or actor)
      → Aggregate function (event pipeline)
      → Command.Commit
          → Persistence strategy (stateful or event-sourced)
          → Event delivery strategy (none, pubsub, or outbox)
  → Result
```

Every command follows the same event-driven domain path defined in [dobro_domain](https://hexdocs.pm/dobro_domain). Execution, persistence, and event delivery strategies control concurrency, storage, and fan-out.

Custom `handle` blocks reuse pipeline steps: `execute_command/2` for the full standard path (specify → identify → aggregate → result → finalize), or `execute_aggregate/2-3` when you only need strategy resolution and persistence. Both macros infer `@aggregate_module` and `__MODULE__`.

---

## Application queries

Application queries define **what callers can read** — their scope, input fields, and which read repo function satisfies them. They live in `QueryDefinition` modules:

```elixir
defmodule MyApp.Archive.App.CategoryQueries do
  use Dobro.App.QueryDefinition

  alias Dobro.App.Types.Query
  alias MyApp.Archive.Ports.CategoryReadRepo

  defquery GetCategory do
    payload do
      field :id, :id, required: true
    end
  end

  defquery ListCategories do
    payload do
      field :tenant_id, :id
      field :query, Query
    end
  end

  defquery_handler Handler, repo: CategoryReadRepo do
    handle GetCategory, :get_category
    handle ListCategories, :list_categories
  end
end
```

### What an application query is

An application query module (for example `CategoryQueries.ListCategories`) is a **typed struct** representing a use case:

- **`scope`** — who can run this query and under what tenant rules
- **`payload`** — the input fields the caller provides (IDs, filters, pagination wrapper)

It does **not** contain SQL, Ecto bindings, joins, or `filterable`/`sortable` declarations. Those belong to the infrastructure `defread` in [dobro_ecto](https://hexdocs.pm/dobro_ecto).

### List query pagination and filtering

For paginated lists, include `Dobro.App.Types.Query` on the application query payload:

```elixir
alias Dobro.App.Types.Query

defquery ListCategories do
  payload do
    field :tenant_id, :id          # application-level filter
    field :query, Query            # page, page_size, filters, order
  end
end
```

`Dobro.App.Types.Query` carries:

| Field | Purpose |
|-------|---------|
| `:page`, `:page_size` | Pagination |
| `:limit` | Alternative to page-based pagination |
| `:filters` | List of `%{field, op, value}` filter clauses |
| `:order` | List of `%{field, direction}` sort clauses |

The query handler converts the application query struct to a plain map (`DTO.to_dto/1`) and passes it to the repo function. The infrastructure `defread` interprets `args[:query]` against its declared `filterable` and `sortable` fields.

### Exists and custom queries

Not every read goes through `defread`. Read repos can expose plain functions for simple checks:

```elixir
# Application query
defquery OfficeExistsForTenant do
  payload do
    field :tenant_id, :id, required: true
  end
end

defquery_handler Handler, repo: OfficeReadRepo do
  handle OfficeExistsForTenant, :office_exists_for_tenant?
end
```

```elixir
# Infrastructure adapter (dobro_ecto) — custom function, no defread
def office_exists_for_tenant?(_input, %Context{} = context) do
  schema() |> exists?(context: context)
end
```

The handler always references a **repo function atom** — whether generated by `defread` or written by hand.

---

## Query handlers

Query handlers validate scope, call the read repo, and return results.

```elixir
defquery_handler Handler, repo: CategoryReadRepo do
  handle GetCategory, :get_category
  handle ListCategories, :list_categories
end
```

### Generated handler behaviour

For `handle QueryModule, :repo_function`, the handler:

1. Initialises a pipeline from the application query struct
2. Resolves the request's tenant (or global) from the `ExecutionContext`
3. Checks the repo serves that scope via `Dobro.App.ScopePolicy.validate_context!/2`
4. Converts the query payload to a DTO map
5. Calls `CategoryReadRepo.adapter().repo_function(dto, context)` (or `/1` for global repos)
6. Returns `{:ok, result}` or `{:error, errors}`

When an `ExecutionContext` with field selection is present (from GraphQL), it is passed as `ReadRepo.Context` so infrastructure queries can limit selected columns. The selection is the query's, not the context's: on entry a route (`Dobro.App.Api`) moves the context's selection onto its query (`Dobro.App.Query.selection/1`), and the pipeline keeps the context it hands on without one. So a handler calling another API with its context does not narrow that call; to narrow it, pass `ExecutionContext.selecting(context, fields)`. A command keeps the selection only for its `returning:` query.

### Custom handler logic

For queries that compose multiple repo calls or apply application logic, use a custom `handle` block:

```elixir
defquery_handler Handler, repo: CategoryReadRepo do
  handle GetCategory, :get_category
  handle ListCategories, :list_categories

  handle EnrichedCategoryList, query, execution_context do
    pipeline(query, execution_context)
    |> call(:list_categories)
    |> bind(fn pipeline ->
      categories = get_from_workspace(pipeline, :list_categories)
      # enrich, transform, etc.
      put_result(pipeline, enriched(categories))
    end)
    |> finalize(:result)
  end
end
```

### Naming records by id (`enrich`)

A result names the records it refers to by id from their owners, through `enrich` (`Dobro.App.Enrich`): beside each id it puts the owner's option for it, batched into one call per loader. Declare it where the result is built:

- a read repo's `defread` declares `enrich` for the rows it reads (`dobro_ecto`, which also offers `from: {ReadRepo, QueryModule}`);
- a query whose handler builds its result (no `defread` returns it whole) declares `enrich` beside its payload. Its route runs them on the handler's result, as far as the request selects them, before casting it.

```elixir
defquery GetSettingsForEdit do
  payload do
    field :kind, SettingsKind, required: true
  end

  result Contracts.SettingsForEditResult

  enrich [[:effective, :overrides, :parent_effective]],
    key: :plan_provider_place_id,
    into: :plan_provider_place,
    api: {Places.Ports.PlacesApi, :list_place_options}
end
```

A query takes `api: {Port, :route}` (the owner's route, called as the system actor in the request's tenant) or `with: {Mod, :fun}`, never `from:`: it names records through their owner's API, not a read repo's query.

---

## Worked example: categories end-to-end

This shows how application and infrastructure queries connect across packages.

### 1. Port (`dobro_spec` + `dobro_ecto`)

```elixir
defmodule MyApp.Archive.Ports.CategoryReadRepo do
  use Dobro.Infra.Data.ReadRepo.PortDefinition
end
```

### 2. Infrastructure query (`dobro_ecto`)

```elixir
defmodule MyApp.Archive.Infra.CategoryReadRepo do
  use Dobro.Infra.Data.ReadRepo,
    port: MyApp.Archive.Ports.CategoryReadRepo,
    schema: MyApp.Archive.CategorySchema,
    scopes: [:global]

  defread ListCategories, type: :list do
    join :tenant, type: :left do
      field :tenant_name, :name, filterable: true, sortable: true
    end

    filterable [:name, :identifier, :tenant_name]
    sortable [:id, :name, :identifier, :tenant_name]

    query fn args, _context ->
      from(c in schema(), as: :category)
      |> maybe_apply_tenant(args[:tenant_id], include_global: true)
    end
  end

  defread GetCategory, type: :one do
    preload :tenant, MyApp.Tenants.TenantSchema, fields: [:id, :name]
  end
end
```

### 3. Application query (`dobro_cqrs` — this package)

```elixir
defmodule MyApp.Archive.App.CategoryQueries do
  use Dobro.App.QueryDefinition
  alias Dobro.App.Types.Query
  alias MyApp.Archive.Ports.CategoryReadRepo

  defcontract Category do
    field :id, :id
    field :name, :string
    field :identifier, :string
  end

  defcontract CategoryList do
    field :meta, Dobro.App.Types.Pagination
    field :items, list_of(Category)
  end

  defquery GetCategory do
    payload do
      field :id, :id, required: true
    end

    result Category
  end

  defquery ListCategories do
    payload do
      field :tenant_id, :id
      field :query, Query
    end

    result CategoryList
  end

  defquery_handler Handler, repo: CategoryReadRepo do
    handle GetCategory, :get_category
    handle ListCategories, :list_categories
  end
end
```

### 4. Public API route (`dobro_cqrs`)

```elixir
defmodule MyApp.Archive.ArchiveApi do
  use Dobro.App.Api,
    port: MyApp.Archive.Ports.ArchiveApi,
    context: {MyApp.Archive, :archive}

  alias MyApp.Archive.App.CategoryQueries

  route :get_category,
    query: CategoryQueries.GetCategory,
    to: CategoryQueries.Handler,
    policy: :archive_read

  route :list_categories,
    query: CategoryQueries.ListCategories,
    to: CategoryQueries.Handler,
    policy: :archive_read
end
```

Query and command modules declare `result` next to `payload`. Routes infer that type; pass `result:` only to override it.

---

## Public API

API modules group commands and queries into a bounded context's public interface:

```elixir
defmodule MyApp.Archive.ArchiveApi do
  use Dobro.App.Api,
    port: MyApp.Archive.Ports.ArchiveApi,
    context: {MyApp.Archive, :archive}

  @read :archive_read
  @manage :archive_manage

  route :list_categories,
    query: CategoryQueries.ListCategories,
    to: CategoryQueries.Handler,
    policy: @read

  route :create_category,
    command: CategoryCommands.CreateCategory,
    to: CategoryCommands.Handler,
    policy: @manage,
    returning: :get_category
end
```

### Route options

| Option | Applies to | Purpose |
|--------|------------|---------|
| `:query` / `:command` | Both | Application query or command module |
| `:to` | Both | Handler module |
| `:policy` | Both | Authorisation (host application concern) |
| `:result` | Both | Optional override of the message's `result` type |
| `:returning` | Command | Route name to invoke after mutation for response shape |

API modules are port adapters. Invoke them directly or expose via GraphQL through [dobro_graphql](https://hexdocs.pm/dobro_graphql).

---

## Shared application types

| Module | Purpose |
|--------|---------|
| `Dobro.App.Types.Query` | Pagination, filtering, and sorting input for list queries |
| `Dobro.App.Types.Pagination` | Pagination metadata in list results |
| `Dobro.App.Types.Identified` | `{id}` result after persist when the public shape comes from `returning:` |
| `Dobro.App.Types.Deleted` | `{id}` result for delete commands |
| `Dobro.App.Types.Filter` | Single filter clause (`field`, `op`, `value`) |
| `Dobro.App.Types.Sort` | Sort clause (`field`, `direction`) |

These types appear on **application query payloads and API result contracts**. Infrastructure `defread` modules declare which fields accept filters and sorts.

---

## Command strategies

| Module | Role |
|--------|------|
| `Dobro.App.Command.Strategy` | Resolves execution, persistence, and delivery strategies |
| `Dobro.App.Command.Commit` | Shared transaction and delivery orchestration |
| `Dobro.App.Command.ExecutionStrategy.*` | Inline, actor-when-identified |
| `Dobro.App.Command.PersistenceStrategy.*` | Stateful (default), event-sourced |
| `Dobro.App.Command.EventDeliveryStrategy.*` | None (default), pubsub, outbox |
| `Dobro.App.Command.EventEnrichment` | Sets every event's `metadata` (correlation, causation, tenant, actor, time) and fills identity fields during commit |
| `Dobro.Cqrs.Config` | Resolves configured strategy keys |

See [Command Strategies RFC](command-strategies.html) for override and combination details.

---

## Main modules

| Module | Role |
|--------|------|
| `Dobro.App.CommandDefinition` | Define commands and inline command handlers |
| `Dobro.App.QueryDefinition` | Define **application** queries and inline query handlers |
| `Dobro.App.CommandHandler` | Command handler macro |
| `Dobro.App.CommandHandler.Pipeline` | Command pipeline steps (`execute_command`, `execute_aggregate`, …) |
| `Dobro.App.QueryHandler` | Query handler macro |
| `Dobro.App.QueryHandler.Pipeline` | Query pipeline — scope, repo call, finalize, prepare_input |
| `Dobro.App.Api` | Public API route DSL |
| `Dobro.App.Types` | Shared Query, Pagination, Identified, Deleted, Filter, Sort types |
| `Dobro.Cqrs.Config` | Strategy configuration |

Scope, scope policy, and event handlers live in [dobro_domain](https://hexdocs.pm/dobro_domain). Infrastructure `defread` lives in [dobro_ecto](https://hexdocs.pm/dobro_ecto).

---

## Related packages

- [dobro_ecto](https://hexdocs.pm/dobro_ecto) — read/write repos and **infrastructure** `defread` definitions
- [dobro_domain](https://hexdocs.pm/dobro_domain) — aggregates invoked by command handlers
- [dobro_runtime](https://hexdocs.pm/dobro_runtime) — aggregate actors and PubSub (optional)
- [dobro_graphql](https://hexdocs.pm/dobro_graphql) — expose API routes over Absinthe

## License

MIT
