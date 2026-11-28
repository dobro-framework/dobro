defmodule Dobro.Infra.Data.IntegrationDeadLetterSchema do
  @moduledoc """
  An event a handler failed repeatedly, on either log. Its cursor moved past it.

  `event_id` is the event's id as text: an integration event's id, or a domain
  event's message id.
  """

  use TypedEctoSchema

  @schema_prefix "shared"
  @primary_key {:id, :id, autogenerate: true}

  typed_schema "integration_dead_letters" do
    field :handler_module, :string
    field :pattern, :string
    field :log, :string
    field :event_id, :string
    field :payload, :map
    field :last_error, :string

    timestamps(updated_at: false, type: :utc_datetime_usec)
  end
end
