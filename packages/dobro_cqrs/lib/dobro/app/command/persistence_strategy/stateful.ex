defmodule Dobro.App.Command.PersistenceStrategy.Stateful do
  @moduledoc """
  Persists aggregate snapshots through WriteRepo ports.

  With `event_store: true` in its opts (from the aggregate's declaration or the
  strategy config), the saved aggregate's events are also appended to the event
  store, in the same transaction as the row: save, enrich the events from the
  saved aggregate, then append them under `EventStore.aggregate_stream_id/2`.
  The write repo must be transactional for that; a remote one is refused with
  `:event_store_requires_transactional_persist`.
  """

  @behaviour Dobro.App.Command.PersistenceStrategy

  alias Dobro.App.Command.EventEnrichment
  alias Dobro.App.EventStore
  alias Dobro.Error
  alias Dobro.Infra.Data.WriteRepo.Persist

  @impl true
  def persist(unit_of_work, events, tenant, message_identity, opts) do
    if Keyword.get(opts, :event_store, false) do
      save_and_journal(unit_of_work, events, tenant, message_identity)
    else
      with {:ok, unit_of_work} <- Persist.save(unit_of_work, events, tenant) do
        {:ok, unit_of_work,
         EventEnrichment.enrich(events, message_identity, unit_of_work, tenant)}
      end
    end
  end

  @impl true
  def transactional_persist?(unit_of_work, events, _tenant, _opts) do
    Persist.transactional?(unit_of_work, events)
  end

  # Row and history together, or neither. Commit already opens a transaction
  # when delivery stages in one; this one nests in it, and stands alone otherwise.
  defp save_and_journal(unit_of_work, events, tenant, message_identity) do
    if Persist.transactional?(unit_of_work, events) do
      Dobro.Infra.Repo.transact(fn ->
        with {:ok, unit_of_work} <- Persist.save(unit_of_work, events, tenant),
             enriched = EventEnrichment.enrich(events, message_identity, unit_of_work, tenant),
             stream_name = EventStore.aggregate_stream_id(unit_of_work.aggregate, tenant),
             :ok <- EventStore.append(stream_name, enriched) do
          {:ok, {unit_of_work, enriched}}
        end
      end)
      |> case do
        {:ok, {unit_of_work, enriched}} -> {:ok, unit_of_work, enriched}
        {:error, _} = error -> error
      end
    else
      {:error, Error.new(:event_store_requires_transactional_persist)}
    end
  end
end
