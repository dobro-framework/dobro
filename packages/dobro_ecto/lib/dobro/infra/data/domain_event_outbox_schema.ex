defmodule Dobro.Infra.Data.DomainEventOutboxSchema do
  @moduledoc """
  Domain events staged in the command's transaction (`Dobro.Ecto.Migrations.Events`).

  Readers order by `(xid, id)`: `xid` is the writing transaction's id, set by
  the column default, so rows from transactions still open are never passed.
  `partition_key` is the aggregate instance; `partition_hash` is generated from it.
  """

  use TypedEctoSchema

  @schema_prefix "shared"
  @primary_key {:id, :id, autogenerate: true}

  typed_schema "domain_event_outbox" do
    field :stream_name, :string
    field :event_payload, :map
    field :message_identity, :map
    field :partition_key, :string
    field :xid, :integer, read_after_writes: true
    field :partition_hash, :integer, read_after_writes: true

    timestamps(updated_at: false, type: :naive_datetime_usec)
  end
end
