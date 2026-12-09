defmodule Dobro.Runtime.DeadLetters.Postgres do
  @moduledoc """
  Dead letters in Postgres: `shared.integration_dead_letters`, for both logs
  (`Dobro.Ecto.Migrations.Events`).

  Options: `retention:` (required, milliseconds) is how long a dead letter is
  kept.
  """

  @behaviour Dobro.Runtime.DeadLetters

  import Ecto.Query

  alias Dobro.Infra.Data.IntegrationDeadLetterSchema
  alias Dobro.Infra.Repo
  alias Dobro.Runtime.Subscription

  @delete_batch 10_000

  @impl true
  def validate_opts!(opts), do: Dobro.Runtime.Outbox.Postgres.validate_opts!(opts)

  @impl true
  def record(%Subscription{} = subscription, message, reason, _opts) do
    Repo.insert_all(IntegrationDeadLetterSchema, [
      %{
        handler_module: Subscription.handler_name(subscription),
        pattern: subscription.key,
        log: Subscription.log_name(subscription),
        event_id: message |> Map.get(:event_id) |> stringify(),
        payload: Map.get(message, :payload),
        last_error: reason |> inspect() |> String.slice(0, 2000),
        inserted_at: DateTime.utc_now()
      }
    ])

    :ok
  end

  @impl true
  def delete(log, id, _opts) do
    log_name = Subscription.log_name(log)

    case IntegrationDeadLetterSchema
         |> where([d], d.id == ^id and d.log == ^log_name)
         |> Repo.delete_all() do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  @impl true
  def prune(log, opts) do
    retention = Keyword.fetch!(opts, :retention)
    cutoff = DateTime.add(DateTime.utc_now(), -retention, :millisecond)
    {:ok, delete_batched(Subscription.log_name(log), cutoff)}
  end

  defp delete_batched(log_name, cutoff) do
    ids =
      from(d in IntegrationDeadLetterSchema,
        where: d.log == ^log_name and d.inserted_at < ^cutoff,
        select: d.id,
        limit: @delete_batch
      )

    {count, _} =
      IntegrationDeadLetterSchema
      |> where([d], d.id in subquery(ids))
      |> Repo.delete_all()

    if count == @delete_batch, do: count + delete_batched(log_name, cutoff), else: count
  end

  defp stringify(nil), do: nil
  defp stringify(value), do: to_string(value)
end
