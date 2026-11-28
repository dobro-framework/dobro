defmodule Dobro.Infra.Data.EventInboxSchema do
  @moduledoc """
  Event ids a handler has applied, for transports that can deliver an event
  more than once. The row is written in the handler's own transaction.
  """

  use TypedEctoSchema

  @schema_prefix "shared"
  @primary_key false

  typed_schema "event_inbox" do
    field :handler_module, :string, primary_key: true
    field :log, :string, primary_key: true
    field :event_id, :string, primary_key: true

    timestamps(updated_at: false, type: :utc_datetime_usec)
  end
end
