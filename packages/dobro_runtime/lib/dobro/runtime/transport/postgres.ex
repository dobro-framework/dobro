defmodule Dobro.Runtime.Transport.Postgres do
  @moduledoc """
  Delivers each subscription from the Postgres outbox, one event at a time.

  One `Dobro.Runtime.Transport.Postgres.Poller` per subscription reads after
  its cursor and moves the cursor in the handler's transaction, so an event is
  never delivered twice and no inbox is needed. A committed insert wakes the
  pollers through `Dobro.Runtime.OutboxListener`; a timer
  (`:domain_poll_interval_ms` / `:integration_poll_interval_ms`) catches a
  missed notification.

  Options:

  - `concurrency:` must be `1`. Sharded concurrency is not available yet.
  - `mode:` `:running` (default) or `:manual`. Manual starts no processes, and
    `drain/3` delivers in the caller, including rows its own open transaction
    wrote (for tests in a sandbox transaction).
  """

  @behaviour Dobro.Runtime.Transport

  alias Dobro.Runtime.Transport.Postgres.Poller

  @impl true
  def validate_opts!(opts) do
    case Keyword.get(opts, :concurrency, 1) do
      1 ->
        :ok

      other ->
        raise ArgumentError,
              "concurrency must be 1, got: #{inspect(other)} (sharded concurrency is not available yet)"
    end

    unless Keyword.get(opts, :mode, :running) in [:running, :manual] do
      raise ArgumentError, "mode must be :running or :manual, got: #{inspect(opts[:mode])}"
    end

    :ok
  end

  @impl true
  def redelivers?(_opts), do: false

  @impl true
  def reads_outbox?(_opts), do: true

  @impl true
  def max_concurrency(_opts), do: 1

  @impl true
  def child_specs(subscriptions, opts) do
    if manual?(opts) do
      []
    else
      [Supervisor.child_spec(Dobro.Runtime.OutboxListener, id: Dobro.Runtime.OutboxListener)] ++
        Enum.map(subscriptions, &Poller.child_spec/1)
    end
  end

  @impl true
  def drain(subscriptions, opts, timeout) do
    if manual?(opts) do
      Enum.each(subscriptions, &Poller.drain_inline/1)
    else
      Enum.each(subscriptions, &Poller.drain(&1, timeout))
    end
  end

  defp manual?(opts), do: Keyword.get(opts, :mode, :running) == :manual
end
