defmodule Dobro.Runtime.DeadLetters do
  @moduledoc """
  Port for events a handler kept failing. Delivery records one after
  `max_failures` attempts, then moves past it so later events flow.

  `record/4` receives the message read from the transport (`:event_id`,
  `:payload`) and runs in the same transaction as the cursor move.

  `delete/3` removes one dead letter (a person has looked at it and decided
  it needs nothing more); `{:error, :not_found}` when there is none.
  """

  alias Dobro.Runtime.{Events, Subscription}

  @callback record(Subscription.t(), map(), term(), keyword()) :: :ok
  @callback prune(Events.log(), keyword()) :: {:ok, non_neg_integer()}
  @callback validate_opts!(keyword()) :: :ok
  @callback delete(Events.log(), term(), keyword()) :: :ok | {:error, :not_found}
  @optional_callbacks prune: 2, validate_opts!: 1, delete: 3
end
