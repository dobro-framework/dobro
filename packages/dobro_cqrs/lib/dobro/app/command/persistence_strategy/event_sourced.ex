defmodule Dobro.App.Command.PersistenceStrategy.EventSourced do
  @moduledoc """
  Persists domain events by appending to the event store.

  Aggregate state is held in memory during command execution and can be rebuilt
  by replaying the stream through `Dobro.App.EventStore.replay/2`.

  The stream is the aggregate's only state, so its events must be journaled
  whole: one whose payload carries a `Dobro.Domain.Secret`, which the event
  store keeps as nil, is refused with `:event_sourced_needs_whole_payload`.
  """

  @behaviour Dobro.App.Command.PersistenceStrategy

  alias Dobro.App.Command.EventEnrichment
  alias Dobro.App.DomainEventCodec
  alias Dobro.App.EventStore
  alias Dobro.Error

  @impl true
  def persist(unit_of_work, events, tenant, message_identity, _opts) do
    with :ok <- journaled_whole(events) do
      enriched = EventEnrichment.enrich(events, message_identity, unit_of_work, tenant)
      stream_name = EventStore.aggregate_stream_id(unit_of_work.aggregate, tenant)

      case EventStore.append(stream_name, enriched) do
        :ok -> {:ok, unit_of_work, enriched}
        error -> error
      end
    end
  end

  # What the journal leaves out could never be replayed, so the state would lose it.
  defp journaled_whole(events) do
    case Enum.find(events, &(not DomainEventCodec.journaled_whole?(&1))) do
      nil ->
        :ok

      %module{} ->
        {:error,
         Error.new(:event_sourced_needs_whole_payload,
           description: "#{inspect(module)} carries a value the event store does not keep"
         )}
    end
  end

  @impl true
  def transactional_persist?(_unit_of_work, _events, _tenant, _opts), do: true
end
