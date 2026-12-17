defmodule Dobro.Infra.Data.DomainEventRecordSchema do
  @moduledoc """
  Append-only domain event records (`Dobro.Ecto.Migrations.EventStore`).

  One column per part of the event: `event_id`, `event_type`, `payload` and
  `metadata`, with the stream position in `event_number`. `tenant_id` and
  `occurred_at` are promoted from the metadata for querying.
  """

  use TypedEctoSchema

  @primary_key {:id, :id, autogenerate: true}
  @schema_prefix "event_store"

  typed_schema "domain_events" do
    field :event_id, :string
    field :stream_name, :string
    field :event_number, :integer
    field :event_type, :string
    field :payload, :map
    field :metadata, :map
    field :tenant_id, :integer
    field :occurred_at, :utc_datetime_usec

    timestamps(updated_at: false, type: :naive_datetime_usec)
  end
end
