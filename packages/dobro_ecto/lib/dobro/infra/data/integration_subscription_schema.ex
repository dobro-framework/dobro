defmodule Dobro.Infra.Data.IntegrationSubscriptionSchema do
  @moduledoc """
  The cursor of one handler on one integration pattern or one domain stream.

  `log` is `"integration"` or `"domain"`; `pattern` holds the pattern or the
  stream name. The cursor is `(last_xid, last_position)`, where the position is
  the integration outbox `position` or the domain outbox `id`. A row whose
  `last_position` is `nil` has no cursor yet.
  """

  use TypedEctoSchema

  @schema_prefix "shared"
  @primary_key false

  typed_schema "integration_subscriptions" do
    field :handler_module, :string, primary_key: true
    field :log, :string, primary_key: true
    field :pattern, :string, primary_key: true
    field :last_xid, :integer
    field :last_position, :integer
    field :failure_count, :integer, default: 0
    field :last_error, :string

    timestamps(type: :utc_datetime_usec)
  end
end
