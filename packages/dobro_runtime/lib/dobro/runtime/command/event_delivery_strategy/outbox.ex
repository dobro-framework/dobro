defmodule Dobro.Runtime.Command.EventDeliveryStrategy.Outbox do
  @moduledoc """
  Stages a command's domain events in the configured domain outbox
  (`config :dobro_runtime, :domain_events, outbox: ...`), in the command's
  transaction when the outbox is transactional.

  Each row carries its stream (the aggregate type) and a partition key: the
  aggregate instance's stream id (`Dobro.App.EventStore.aggregate_stream_id/2`,
  `<stream>/<tenant partition>/<identity>`), so the outbox is partitioned
  exactly as the event store is.
  """

  @behaviour Dobro.App.Command.EventDeliveryStrategy

  alias Dobro.App.EventStore
  alias Dobro.Runtime.Outbox

  @impl true
  def stage([], _context, _opts), do: :ok

  def stage(events, %{aggregate: %module{} = aggregate} = context, _opts) do
    Outbox.stage(:domain, events, %{
      stream_name: module.__stream_name__(),
      partition_key: EventStore.aggregate_stream_id(aggregate, Map.get(context, :tenant))
    })
  end

  @impl true
  def deliver(_events, _context, _opts), do: :ok

  @impl true
  def transactional_stage?, do: Outbox.transactional?(:domain)
end
