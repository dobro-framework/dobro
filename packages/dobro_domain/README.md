# Dobro Domain

Domain-driven design building blocks for Elixir: aggregates, value objects, domain events, specifications, execution context, and event handlers.

Use this package to model business rules and domain structure in isolation from databases, HTTP, GraphQL, and other infrastructure. The programming model is **event-centric** — every aggregate mutation records domain events and applies them to in-memory state before anything is persisted. Whether you store aggregate snapshots or rebuild state from an event stream downstream, the domain code stays the same.

## Requirements

- Elixir ~> 1.14
- [dobro_schema](https://hexdocs.pm/dobro_schema) ~> 0.1

## Installation

```elixir
def deps do
  [
    {:dobro_domain, "~> 0.1.0"},
    {:dobro_schema, "~> 0.1.0"}
  ]
end
```

## Concepts

| Concept | Module | Purpose |
|---------|--------|---------|
| Aggregate | `Dobro.Domain.Aggregate` | Consistency boundary; all mutations produce events |
| Entity | `Dobro.Domain.Entity` | Identity-bearing child inside an aggregate; compared by identity |
| Value object | `Dobro.Domain.ValueObject` | Immutable, validated types compared by value |
| Domain event | `Dobro.Domain.EventDefinition` | Typed, versioned record of something that happened |
| Specification | `Dobro.Domain.Specification` | Precondition checked before a command runs |
| Event handler | `Dobro.App.EventHandler` | Reacts to published domain events |
| Execution context | `Dobro.App.ExecutionContext` | Auth, tenant, and selection passed to handlers |

Prefer a **value object** when there is no identity. Prefer an **entity** when a nested object has its own id and lifecycle under the root. Prefer a separate **aggregate** when the object needs its own consistency boundary.

## Event-driven state transitions

Every aggregate operation follows the same pipeline, regardless of persistence strategy:

```
Input (contract)
  → pipeline/1 or pipeline/2
  → add_event/2 or add_event/3
  → apply_changes/1
  → {:ok, %{value: aggregate, events: events}}
     — or —
  → {:error, errors}
```

1. **Record intent** — `add_event/3` appends one or more domain events against the current aggregate state.
2. **Apply events** — `apply_changes/1` versions each event, applies it to the aggregate via `defapply/2`, and increments `version`.
3. **Verify invariants** — business rules declared with `definvariant/2` are checked on the resulting state.
4. **Return result** — the updated aggregate and event list are handed to the command handler for persistence.

This is the same model used by frameworks like Axon: events are the source of truth for *what changed*; the storage layer decides *how* that change is recorded (stateful tables today, event streams at release).

---

## Value objects

Value objects wrap validated data. They are immutable, compared by value, and reusable as field types in aggregates, contracts, and events.

Dobro provides two patterns.

### Singular value objects

For a single wrapped value (email, phone number, URL, identifier):

```elixir
defmodule MyApp.EmailAddress do
  use Dobro.Domain.ValueObject.Singular,
    type: :string,
    validate: [{:format, "^[^\\s]+@[^\\s]+$"}]
end

MyApp.EmailAddress.new("user@example.com")
#=> {:ok, %MyApp.EmailAddress{value: "user@example.com"}}

MyApp.EmailAddress.new("not-an-email")
#=> {:error, [%Dobro.Error{...}]}

# Extract the raw value
MyApp.EmailAddress.value(%MyApp.EmailAddress{value: "user@example.com"})
#=> "user@example.com"
```

Singular value objects also accept a bare string in `new/1`:

```elixir
MyApp.EmailAddress.new("user@example.com")
```

### Composite value objects

For structured data with multiple fields:

```elixir
defmodule MyApp.Address do
  use Dobro.Domain.ValueObject

  schema do
    field :company_name, :string
    field :address_line1, :string, required: true
    field :address_line2, :string
    field :town, :string, required: true
    field :postcode, :string, required: true, validate: [{:format, "^[A-Z0-9 ]+$"}]
    field :country, :string
  end
end

MyApp.Address.new(%{
  address_line1: "1 High Street",
  town: "London",
  postcode: "SW1A 1AA"
})
#=> {:ok, %MyApp.Address{...}}
```

### Loading from persistence

Use `load/1` when hydrating from a database row or event payload — validation and invariants are skipped:

```elixir
MyApp.Address.load(%{
  address_line1: "1 High Street",
  town: "London",
  postcode: "SW1A 1AA"
})
#=> {:ok, %MyApp.Address{...}}

MyApp.EmailAddress.load("user@example.com")
#=> {:ok, %MyApp.EmailAddress{value: "user@example.com"}}
```

Use `new/1` at system boundaries (API input, command payloads) where validation must run.

### A blank value is no value

A form posts an optional section whether or not it was filled in. Declare
`blank_as_nil: true` and `new/1` returns `{:ok, nil}` when every field is blank
(left out, `nil`, `""`, `[]`, only spaces on a `trim: true` field, or a nested
`blank_as_nil` value object that is blank), so the field holds nothing and
`changed?` sees no change:

```elixir
defmodule MyApp.Reminder do
  use Dobro.Domain.ValueObject, blank_as_nil: true

  schema do
    field :description, :string, required: true, trim: true
    field :due_on, :date
  end
end

MyApp.Reminder.new(%{description: " ", due_on: nil})
#=> {:ok, nil}

MyApp.Reminder.new(%{due_on: ~D[2026-12-04]})
#=> {:error, [%Dobro.Error{reason: :required, path: :description, ...}]}
```

Validation runs only when some field is set; defaults and computed fields do not count.

### A field that follows from others

When one field follows from others whoever builds the value, declare
`prepare:` and the value object shapes its own input before it is cast. The
function takes the input (keys read as the fields' atoms, values not cast yet)
and returns it. It runs in `new/1` after the blank check, never in `load/1`:

```elixir
defmodule MyApp.Coverage do
  use Dobro.Domain.ValueObject, prepare: :cover_purchaser

  schema do
    field :plan_for, MyApp.PlanFor, default: :purchaser
    field :purchaser_person_id, :id, required: true
    field :covered_person_id, :id
  end

  # A plan for the purchaser covers the purchaser.
  def cover_purchaser(input) do
    if Map.get(input, :plan_for, :purchaser) in [nil, :purchaser, "purchaser"],
      do: Map.put(input, :covered_person_id, Map.get(input, :purchaser_person_id)),
      else: input
  end
end
```

A field's own `prepare:` (see `Dobro.Schema`) is the holder shaping a child; this is the
value object shaping itself, so every contract and aggregate that holds it gets
the rule.

### Invariants on value objects

Value objects support the same `definvariant/2` macro as aggregates:

```elixir
defmodule MyApp.Age do
  use Dobro.Domain.ValueObject.Singular, type: :integer

  definvariant must_be_positive(%{value: age}) when age > 0, do: :ok
  definvariant must_be_positive(_), do: {:error, :must_be_positive}
end
```

### Using value objects in aggregates

Reference value object modules directly as field types:

```elixir
state do
  field :email_address, MyApp.EmailAddress
  field :address, MyApp.Address, required: true
end
```

When persisting or serialising events, use `Dobro.Domain.ValueObject.value/1` to extract plain data.

---

## Entities

Entities are classic DDD **child** types: they have identity, live inside an aggregate, and have no events or persistence strategy of their own. Mutations go through the owning aggregate's event pipeline.

```elixir
defmodule MyApp.OrderLine do
  use Dobro.Domain.Entity
  # use Dobro.Domain.Entity, identity: :line_id

  schema do
    # :id injected as immutable (or the configured identity field)
    field :product_id, :id, required: true
    field :quantity, :integer, required: true
  end

  definvariant quantity_positive(%{quantity: q}) when q > 0, do: :ok
  definvariant quantity_positive(_), do: {:error, :quantity_must_be_positive}
end
```

| Callback | Role |
|----------|------|
| `new/1` | Validate + invariants at boundaries (identity may be set once on create) |
| `load/1` | Hydrate from DB/event payloads without validation |
| `value/1` | Plain map for serialisation |
| `equal?/2` | Same module + same identity field value |
| `identity/1` | Value of `__identity_field__/0` |

Use entities as aggregate state field types, often in a list:

```elixir
state do
  field :lines, list_of(MyApp.OrderLine), default: []
end
```

`defapply` still hydrates **root** fields. It works when the event replaces a whole `lines` list. Deltas (add/update one line) use a custom `apply/2` with ordinary `Enum` updates.

### Stateful association mapping

In `dobro_ecto` WriteRepo mappings, map a `list_of(Entity)` field to a `has_many` with a **bare atom** (full rows). Id-lists keep the `{assoc, fk}` form:

```elixir
mappings: [
  associations: [
    role_ids: {:role_links, :role_id},  # id-list
    lines: :order_lines                 # list_of(OrderLine)
  ]
]
```

Dobro only shapes attrs. The Ecto schema should `cast_assoc(:order_lines)` (typically with `on_replace: :delete`) so child rows sync by primary key. Align the entity `identity:` field with that PK.

Event-sourced persistence needs no special casing — children are rebuilt with the aggregate via `apply/2`.

---

## Aggregates

An aggregate is the consistency boundary for a cluster of domain objects. All changes go through explicit functions that emit events.

### Identity

```elixir
use Dobro.Domain.Aggregate

identity do
  field :case_id, :id
end
```

One field may be declared on one line: `identity :case_id, :id`. An identity field may hold a value object (`identity :subject, RecordRef`); a write repo finds it by the columns its `mappings:` write it to (`subject: {:spread, type: :subject_type, id: :subject_id}`), and its actor and event stream know it by its fields, so `subject` names the same aggregate as flat `subject_type` and `subject_id` would.

Omit `identity do` to default to `field :id, :id`. Identity fields are injected as `immutable: true` and must not be redeclared on `state`. `__identity_fields__/0` is used when copying identity into event payloads and when seeding WriteRepo inserts. Command `identity do` blocks remain the lookup key for actors / event streams / `get_by` and must use the same field names.

### Complete example

The following is adapted from a real bounded context — an `Office` aggregate with create and update operations, value object fields, contracts, events, and invariants:

```elixir
defmodule MyApp.Office do
  use Dobro.Domain.Aggregate

  alias MyApp.{Address, EmailAddress, PhoneNumber, Url}
  alias MyApp.OfficeEvents, as: Events

  # Aggregate state — :id and :version are injected
  state do
    field :name, :string, required: true, validate: [{:min_length, 3}]
    field :abbreviation, :string, required: true
    field :phone_number, PhoneNumber
    field :email_address, EmailAddress
    field :website_url, Url
    field :address, Address, required: true
  end

  # Input contracts — one per operation
  defcontract Create do
    field :name, :string, required: true
    field :abbreviation, :string, required: true
    field :phone_number, PhoneNumber
    field :email_address, EmailAddress
    field :website_url, Url
    field :address, Address, required: true
  end

  defcontract ChangeAddress do
    field :address, Address, required: true
  end

  # Create — no existing aggregate
  def create(%Create{} = input) do
    pipeline(input)
    |> add_event(Events.OfficeCreated)
    |> apply_changes()
  end

  # Update — existing aggregate as first argument
  def change_address(%__MODULE__{} = office, %ChangeAddress{} = input) do
    pipeline(office, input)
    |> add_event(Events.OfficeAddressChanged)
    |> apply_changes()
  end

  # Event application — how each event mutates state
  defapply Events.OfficeCreated
  defapply Events.OfficeAddressChanged, [:address]

  # Invariants — checked after all events are applied
  definvariant must_have_contact(%{email_address: email}) when not is_nil(email), do: :ok
  definvariant must_have_contact(%{phone_number: phone}) when not is_nil(phone), do: :ok
  definvariant must_have_contact(_), do: {:error, :must_have_contact}
end
```

### State fields

The `state do` block declares persisted aggregate fields. Every aggregate includes a required `version` field and an identity field (default `:id`) automatically unless you declare the identity field yourself.

| Option | Effect |
|--------|--------|
| `required: true` | Field must be present after event application |
| `immutable: true` | Field cannot change once set (identity is injected this way) |
| `validate: [...]` | Validation rules from `dobro_schema` |
| Custom type module | Value object, entity, or nested contract type |

### Operation contracts

Each aggregate function accepts a typed contract defined with `defcontract`. Command handlers cast command payloads into these contracts before calling the aggregate:

```elixir
defcontract Update do
  field :name, :string
  field :identifier, :string
end
```

Contracts are independent of aggregate state — they describe the input to a single operation.

### The aggregate pipeline

#### Starting a pipeline

```elixir
# Create — no existing aggregate
pipeline(%Create{name: "HQ", abbreviation: "HQ", address: address})

# Update — pass existing aggregate and input contract
pipeline(existing_office, %ChangeAddress{address: new_address})
```

#### Recording events

Pass an event module (payload built from contract input):

```elixir
|> add_event(Events.OfficeCreated)
```

Or pass the event module with a post-transform `(aggregate, attrs) -> attrs` when the
payload is mostly convention-mapped but needs a few extra fields:

```elixir
|> add_event(Events.UserInvited, fn user, attrs ->
  Map.merge(attrs, %{email: user.email, username: user.username, invitation_accepted_at: nil})
end)

|> add_event(Events.UserDeleted, &with_deleted_at/2)
```

Or pass a builder function `(aggregate, input) -> event` for fully custom assembly:

```elixir
|> add_event(&office_deleted_event/2)

def office_deleted_event(%__MODULE__{id: id}, _input) do
  Events.OfficeDeleted.new(%{
    payload: %{id: id, deleted_at: DateTime.utc_now(:microsecond)}
  })
end
```

#### Conditional events

Emit events only when specific fields changed, using `changed?/1` from `Dobro.State`:

```elixir
def update(%__MODULE__{} = category, %Update{} = input) do
  pipeline(category, input)
  |> add_event(Events.CategoryMoved, &Map.put(&2, :original_parent_id, &1.parent_id),
    if: changed?(:parent_id)
  )
  |> add_event(Events.CategoryRenamed, &Map.put(&2, :original_name, &1.name),
    if: changed?(:name)
  )
  |> apply_changes()
end
```

`changed?(:field)` expands to `{:changed, :field}`, which compares the aggregate's current value with the contract input.

#### Applying changes

```elixir
|> apply_changes()
```

This step:

1. Assigns a monotonically increasing `version` to each event.
2. Applies each event to the aggregate via the matching `defapply/2` clause.
3. Runs all `definvariant/2` checks on the resulting state.
4. Returns `{:ok, %{value: aggregate, events: events}}` or `{:error, errors}`.

Command handlers in `dobro_cqrs` expect this return shape — `result.value` becomes the persisted aggregate and `result.events` are passed to the persistence layer.

### Event application (`defapply`)

Two forms:

```elixir
# Apply all fields from the event payload to the aggregate
defapply Events.OfficeCreated

# Apply only specific fields — others on the aggregate are unchanged
defapply Events.OfficeAddressChanged, [:address]

# Delete events with no state mutation (aggregate is removed by persistence)
defapply Events.CategoryDeleted, []
```

When no `defapply` clause matches, a warning is logged and the aggregate is returned unchanged. Always define `defapply` for every event your aggregate emits.

### Delete operations

Deletes emit a `*Deleted` event. The persistence layer uses the event name to resolve a `:delete` operation:

```elixir
def delete(%__MODULE__{} = template, %Delete{} = input) do
  pipeline(template, input)
  |> add_event(Events.TemplateDeleted, &with_deleted_at/2)
  |> apply_changes()
end

defapply Events.TemplateDeleted
```

### Stream names

Every aggregate defines `__stream_name__/0`: the name every stream of its instances starts with, which event handlers and projectors subscribe to, cursors are kept on, and the event store and outbox file events under. It is stored for the life of the data, so it is declared apart from the module, and an aggregate without it does not compile:

```elixir
use Dobro.Domain.Aggregate, stream: "offices.office"
```

Events are named the same way (`namespace:` on `Dobro.Domain.EventDefinition`, required; `name:` on a `defevent` renamed after its rows were written), and `Dobro.Domain.Names` finds the module behind a stored name. Call `Dobro.Domain.Names.verify!/0` when the application starts and from its test suite: two modules declaring one name fail there.

---

## Domain events

Events are immutable records of something that happened. Define them in a dedicated module:

```elixir
defmodule MyApp.OfficeEvents do
  use Dobro.Domain.EventDefinition

  # Nested contracts for structured payloads
  defcontract Address do
    field :company_name, :string
    field :address_line1, :string
    field :address_line2, :string
    field :town, :string
    field :postcode, :string
    field :country, :string
  end

  defevent OfficeCreated do
    payload do
      field :name, :string
      field :abbreviation, :string
      field :phone_number, :string
      field :email_address, :string
      field :website_url, :string
      field :address, Address
    end
  end

  defevent OfficeAddressChanged do
    payload do
      field :id, :id
      field :address, Address
    end
  end

  defevent OfficeDeleted do
    payload do
      field :id, :id
      field :deleted_at, :datetime
    end
  end
end
```

### Event structure

Every event struct includes:

| Field | Purpose |
|-------|---------|
| `:id` | The event's identity, generated by `new/1` |
| `:version` | Sequence number within the aggregate's event stream (set during `apply_changes/1`) |
| `:metadata` | The envelope (`Dobro.Domain.Messages.EventMetadata`), set when the command commits |
| `:payload` | Typed payload contract: the fact |

### Creating events

Inside aggregate functions, pass an event module to `add_event/3` and the payload is built automatically from the contract input:

```elixir
|> add_event(Events.OfficeCreated)
```

For custom payloads, build the event explicitly:

```elixir
Events.CategoryMoved.new(%{
  payload: %{
    id: aggregate.id,
    original_parent_id: aggregate.parent_id,
    parent_id: input.parent_id
  }
})
```

`Event.new/1` validates the payload and generates the event's `id` when one is not supplied.

### Event metadata

A payload field is domain state. Everything about the recording of an event
(who, when, where, and what caused it) is provenance and lives in `metadata`,
which the commit sets on every event before storage and delivery:

```elixir
%Dobro.Domain.Messages.EventMetadata{
  correlation_id: "uuid",  # shared across a business transaction
  causation_id: "uuid",    # the id of the command that raised the event
  tenant_id: 61,           # the context's tenant; nil under a global context
  actor: %Dobro.Domain.Messages.Actor{type: "user", id: 5, name: "Ada Lovelace"},
  occurred_at: ~U[2026-01-02 03:04:05Z]
}
```

So no payload (and no aggregate state) carries `tenant_id`, an author or an
`occurred_at` unless it is a fact of the domain (a note's author is; who ran a
command is not). Dobro carries the actor as plain data and has no notion of an
"author": the application interprets `actor.type`.

Commands keep their own `Dobro.Domain.Messages.MessageIdentity` (`id`,
`correlation_id`, `causation_id`) in flight; an event's correlation and
causation derive from it. A command run from an API route starts a new
correlation unless its context says what it is done on behalf of:
`ExecutionContext.caused_by(context, event)` makes every command run with
the context carry the event's correlation and name the event as its
causation, so what a handler or a job records follows from the event it
reacted to. A job carries the event's id and correlation id in its
arguments and rebuilds the cause from them.

### Event payloads vs aggregate types

Event payloads often use primitive types (`:string`) even when the aggregate uses value objects (`EmailAddress`). This keeps serialised events stable and transport-friendly. Value objects are cast when events are applied back to the aggregate via `defapply`.

---

## Specifications

Specifications express preconditions that must hold **before** a command executes. Unlike invariants (checked after events are applied), specifications can read external state through ports. Declare each with `defspecification Name, opts do … end` in a module that holds them (`use Dobro.Domain.SpecificationDefinition`); the options are `Dobro.Domain.Specification`'s:

```elixir
defmodule MyApp.Specifications do
  use Dobro.Domain.SpecificationDefinition

  defspecification TemplateIdentifierMustBeUnique,
    ports: [MyApp.Ports.TemplateReadRepo],
    reason: :template_identifier_must_be_unique,
    description: "Template identifier must be unique" do
    # Pattern match on the command contract
    def satisfied_by?(%{contract: %{identifier: id, tenant_id: tenant_id}}) do
      !template_read_repo().template_identifier_exists?(%{
        identifier: Dobro.Domain.ValueObject.value(id),
        tenant_id: tenant_id
      })
    end

    # Different contract, same specification — update with identity
    def satisfied_by?(%{
          contract: %{identifier: id, tenant_id: tenant_id},
          identity: %{id: template_id}
        }) do
      !template_read_repo().template_identifier_exists?(%{
        identifier: Dobro.Domain.ValueObject.value(id),
        tenant_id: tenant_id,
        ignore_template_ids: [template_id]
      })
    end
  end
end
```

Reference specifications in command handlers:

```elixir
handle CreateTemplate, :create,
  contract: Template.Create,
  if: [MyApp.Specifications.TemplateIdentifierMustBeUnique]
```

When a specification fails, the command handler returns an error with the configured `reason` and `description` without invoking the aggregate.

---

## Event handlers

Event handlers react to published domain events. Define a handler module and register it as a `Dobro.Ports.EventHandler` adapter:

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

Register in your adapter registry:

```elixir
defmodule MyApp.AdapterRegistry do
  use Dobro.Spec.AdapterRegistry

  register MyApp.OnCategoryRenamed
end
```

When using `dobro_runtime`, `Dobro.Runtime.Events.Supervisor` starts a poller for each registered handler at application boot. A `:with_work` handler (the default) runs in a transaction with its cursor move, so its writes apply once; side effects outside the database (emails, HTTP calls) should still be idempotent.

A handler that has never run starts at the end of the outbox (`start: :end`). Use `start: :retained` to replay what the outbox still holds; the outbox keeps events only for its retention, so it is not a history.

For read-model updates, use `Dobro.App.Projector` from `dobro_ecto` instead of a raw event handler.

---

## Execution context and scope

These modules support the application layer (`dobro_cqrs`) but live in the domain package because they carry domain-relevant context.

### ExecutionContext

Passed to command and query handlers:

```elixir
context = Dobro.App.ExecutionContext.new(
  auth_context: auth_context,
  tenant: tenant_context,
  selection: selection          # field selection from GraphQL, or nil
)

MyApp.OfficeCommands.Handler.execute(command, context)
```

| Field | Purpose |
|-------|---------|
| `:auth_context` | Authenticated user and permissions |
| `:tenant` | Resolved tenant for multi-tenant operations |
| `:selection` | Which fields to read, for the next route called (GraphQL's, or `selecting/2`'s) |

### Scope

A request runs in one scope: global (`%GlobalContext{}`) or one tenant
(`%TenantContext{}`), set on its `ExecutionContext`. Commands and queries do
not declare a scope or take a tenant in their payload; they act in the
request's.

### ScopePolicy

`Dobro.App.ScopePolicy.validate_context!/2` checks that a request's scope is one a read repository serves (its `scopes:`) and suits its tenant strategy. Called automatically by query handlers; it raises a clear error when, for example, a global request hits a schema-per-tenant repo.

### Selection

`Dobro.App.Selection` represents which scalar fields and associations a client requested. GraphQL generates selections automatically; read repos in `dobro_ecto` consume them to avoid over-fetching.

A selection is part of the request, not the context. The route called with it takes it off the context and puts it on its query (`query.__meta__`; `Dobro.App.Query.selection/1` reads it), so the context the route's handler gets has none. A route that handler calls with its context reads whole results, and a command keeps the selection only for its `returning:` query. So an inner call is never narrowed to the outer request's fields:

```elixir
# documentsConfirmAttachment { result { id } } selects [:id] for the command.
# Its handler's call to ListItems still reads the item's kind and name.
list_items_api().get_list_item(%{id: type_id}, context)
```

A caller narrows an inner read itself with `ExecutionContext.selecting/2` (built by `Selection.new/1`: field names, and `{association, fields}`):

```elixir
context = Dobro.App.ExecutionContext.selecting(context, [:id, :name, tenant: [:id]])
list_items_api().list_list_items(%{kind: :attachment_type}, context)
```

It selects every field it then uses; anything else comes back nil. Narrow reads that are heavy unless narrowed (lists, records with preloads or enrichments); a one-row lookup is cheapest left whole.

---

## Testing aggregates in isolation

Aggregates have no infrastructure dependencies. Test them directly:

```elixir
test "creates an office" do
  {:ok, %{value: office, events: events}} =
    MyApp.Office.create(%MyApp.Office.Create{
      name: "Head Office",
      abbreviation: "HO",
      address: address_fixture()
    })

  assert office.name == "Head Office"
  assert office.version == 1
  assert [%MyApp.OfficeEvents.OfficeCreated{}] = events
end

test "rejects office without contact details" do
  assert {:error, _errors} =
           MyApp.Office.create(%MyApp.Office.Create{
             name: "Head Office",
             abbreviation: "HO",
             address: address_fixture()
             # no email or phone
           })
end

test "emits rename event only when name changes" do
  category = category_fixture(%{name: "Old Name"})

  {:ok, %{events: events}} =
    MyApp.Category.update(category, %MyApp.Category.Update{
      parent_id: category.parent_id,
      name: "Old Name"    # unchanged
    })

  refute Enum.any?(events, &match?(%MyApp.CategoryEvents.CategoryRenamed{}, &1))
end
```

---

## Persistence and event sourcing

The domain layer is **storage-agnostic**. Aggregates always mutate through events; how those events and resulting state are stored is configured in `dobro_ecto` and `dobro_cqrs`:

| Strategy | Domain impact | Storage |
|----------|---------------|---------|
| **Stateful persistence** | None — same aggregate functions and events | Aggregate snapshot + events in relational tables |
| **Event-sourced persistence** | None — same aggregate functions and events | Append-only event stream; state rebuilt by replay |

Both strategies implement `Dobro.App.Command.PersistenceStrategy`. Per-aggregate configuration lets you mix strategies within one application — for example, event-sourced order processing alongside stateful reference data.

The domain package never imports Ecto, PubSub, or runtime modules. Your aggregates, events, and value objects compile and test with only `dobro_schema` as a dependency.

---

## Main modules

| Module | Role |
|--------|------|
| `Dobro.Domain.Aggregate` | Aggregate root macro with event pipeline |
| `Dobro.Domain.Entity` | Child entity macro (identity-bearing nested type) |
| `Dobro.Domain.ValueObject` | Composite value object macro |
| `Dobro.Domain.ValueObject.Singular` | Single-field value object macro |
| `Dobro.Domain.EventDefinition` | Domain event struct generation (`defevent`, `payload`) |
| `Dobro.Domain.Specification` | Precondition specifications for commands |
| `Dobro.Domain.SpecificationContext` | Context passed to `satisfied_by?/1` |
| `Dobro.Domain.Messages.MessageIdentity` | Correlation and causation IDs |
| `Dobro.Domain.Id` | UUID generation for message identities |
| `Dobro.Domain.Invariants` | `definvariant/2` macro for aggregates and value objects |
| `Dobro.App.EventHandler` | Event handler adapter macro |
| `Dobro.App.ExecutionContext` | Handler execution context |
| `Dobro.App.Scope` | Scope resolution |
| `Dobro.App.ScopePolicy` | Scope and read-repo compatibility validation |
| `Dobro.App.Selection` | Field selection for partial query results |

---

## Related packages

- [dobro_schema](https://hexdocs.pm/dobro_schema) — validation, contracts, and pipeline primitives used by aggregates
- [dobro_cqrs](https://hexdocs.pm/dobro_cqrs) — command handlers invoke aggregate functions and persist results
- [dobro_ecto](https://hexdocs.pm/dobro_ecto) — write repos persist aggregates; projectors build read models from events
- [dobro_runtime](https://hexdocs.pm/dobro_runtime) — delivers persisted events to handlers over PubSub

## License

MIT
