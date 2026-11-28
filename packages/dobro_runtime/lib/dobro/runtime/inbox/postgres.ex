defmodule Dobro.Runtime.Inbox.Postgres do
  @moduledoc """
  The inbox in Postgres: `shared.event_inbox` (`Dobro.Ecto.Migrations.Events`).

  Options: `retention:` (required, milliseconds). It must be longer than the
  longest time a transport may take to deliver an event again.
  """

  @behaviour Dobro.Runtime.Inbox

  alias Dobro.Infra.Data.EventInboxSchema
  alias Dobro.Infra.Repo
  alias Dobro.Runtime.Subscription

  @delete_batch 10_000

  @impl true
  def validate_opts!(opts), do: Dobro.Runtime.Outbox.Postgres.validate_opts!(opts)

  @impl true
  def record(%Subscription{} = subscription, event_id, _opts) when is_binary(event_id) do
    row = %{
      handler_module: Subscription.handler_name(subscription),
      log: Subscription.log_name(subscription),
      event_id: event_id,
      inserted_at: DateTime.utc_now()
    }

    case Repo.insert_all(EventInboxSchema, [row], on_conflict: :nothing) do
      {1, _} -> :new
      {0, _} -> :seen
    end
  end

  @impl true
  def prune(log, opts) do
    retention = Keyword.fetch!(opts, :retention)
    cutoff = DateTime.add(DateTime.utc_now(), -retention, :millisecond)
    log_name = Subscription.log_name(log)
    {:ok, delete_batched(log_name, cutoff)}
  end

  # The table has a composite key, so batches are chosen by `ctid`.
  defp delete_batched(log_name, cutoff) do
    sql = """
    DELETE FROM shared.event_inbox
     WHERE ctid IN (
       SELECT ctid FROM shared.event_inbox
        WHERE log = $1 AND inserted_at < $2
        LIMIT $3
     )
    """

    {:ok, %{num_rows: count}} = Repo.query(sql, [log_name, cutoff, @delete_batch], log: false)
    if count == @delete_batch, do: count + delete_batched(log_name, cutoff), else: count
  end
end
