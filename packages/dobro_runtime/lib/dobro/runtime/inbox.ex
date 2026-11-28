defmodule Dobro.Runtime.Inbox do
  @moduledoc """
  Port for the event ids a handler has applied, so a transport that can
  deliver an event twice applies its effects once.

  `record/3` runs inside the handler's transaction, before the handler. It
  returns `:seen` when the id is already recorded, and delivery then skips the
  handler. For that to give exactly-once effects, the inbox must live in the
  handler's own database.

  The core Postgres transport never delivers an event twice, so it works with
  `Dobro.Runtime.Inbox.None`.
  """

  alias Dobro.Runtime.{Events, Subscription}

  @callback record(Subscription.t(), String.t(), keyword()) :: :new | :seen
  @callback prune(Events.log(), keyword()) :: {:ok, non_neg_integer()}
  @callback validate_opts!(keyword()) :: :ok
  @optional_callbacks validate_opts!: 1
end
