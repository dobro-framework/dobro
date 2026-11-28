defmodule Dobro.Runtime.Transport do
  @moduledoc """
  Port for how events reach their handlers.

  - `child_specs/2` returns the processes that deliver the given subscriptions.
  - `drain/3` delivers what is waiting before returning (tests, projection waits).
  - `redelivers?/1` says whether an event may reach a handler twice. If so,
    `:with_work` handlers need an inbox.
  - `reads_outbox?/1` says whether it reads the outbox itself, which needs an
    outbox with the reader callbacks.
  - `max_concurrency/1` (optional, default `1`) bounds a subscription's
    `concurrency`.
  - `relay_child_specs/2` (optional) moves staged events from the outbox to a
    broker.

  A transport's `mode: :manual` option starts no processes; `drain/3` then
  delivers in the caller.
  """

  alias Dobro.Runtime.{Events, Subscription}

  @callback child_specs([Subscription.t()], keyword()) :: [Supervisor.child_spec()]
  @callback drain([Subscription.t()], keyword(), timeout()) :: :ok
  @callback redelivers?(keyword()) :: boolean()
  @callback reads_outbox?(keyword()) :: boolean()
  @callback max_concurrency(keyword()) :: pos_integer()
  @callback relay_child_specs(Events.log(), keyword()) :: [Supervisor.child_spec()]
  @callback validate_opts!(keyword()) :: :ok
  @optional_callbacks max_concurrency: 1, relay_child_specs: 2, validate_opts!: 1

  @doc false
  @spec max_concurrency(module(), keyword()) :: pos_integer()
  def max_concurrency(transport, opts) do
    if function_exported?(transport, :max_concurrency, 1),
      do: transport.max_concurrency(opts),
      else: 1
  end
end
