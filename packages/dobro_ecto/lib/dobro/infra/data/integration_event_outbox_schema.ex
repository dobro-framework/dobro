defmodule Dobro.Infra.Data.IntegrationEventOutboxSchema do
  @moduledoc """
  Public integration events staged in the caller's transaction.

  Readers order by `(xid, position)`: `xid` is the writing transaction's id,
  set by the column default, so rows from transactions still open are never
  passed. `routing_key` is `{topic}.{event_name}`. `partition_key` is the
  subject id and becomes the broker record key; `partition_hash` is generated
  from it.
  """

  use TypedEctoSchema

  @schema_prefix "shared"
  @primary_key false

  typed_schema "integration_event_outbox", prefix: "shared" do
    field :position, :integer, primary_key: true, read_after_writes: true
    field :id, :binary_id
    field :topic, :string
    field :event_name, :string
    field :routing_key, :string
    field :payload, :map
    field :causation_id, :binary_id
    field :correlation_id, :string
    field :partition_key, :string
    field :subject_type, :string
    field :subject_id, :string
    field :occurred_at, :utc_datetime_usec
    field :xid, :integer, read_after_writes: true
    field :partition_hash, :integer, read_after_writes: true

    timestamps(updated_at: false, type: :utc_datetime_usec)
  end
end
