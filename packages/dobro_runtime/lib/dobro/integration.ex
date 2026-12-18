defmodule Dobro.Integration do
  @moduledoc """
  Publish integration events and inspect the integration catalog.

  `publish/1` stages the event in the configured integration outbox
  (`config :dobro_runtime, :integration_events, outbox: ...`). The Postgres
  outbox writes on the current connection and raises when no transaction is
  open. Subscribers do not call this module to receive events.
  """

  alias Dobro.Ports.EventHandler
  alias Dobro.Runtime.Outbox

  @doc """
  Stages an integration event. Required keys: `:topic`, `:event_name`.

  Optional: `:payload`, `:id`, `:causation_id` (the domain event it comes
  from), `:correlation_id` (that event's, so a handler reacting to it can
  carry it on: `ExecutionContext.caused_by/2`), `:partition_key`,
  `:subject_type`, `:subject_id`, `:occurred_at`.
  """
  @spec publish(map()) :: :ok
  def publish(event) when is_map(event) do
    case Outbox.stage(:integration, [event], %{}) do
      :ok -> :ok
      {:error, reason} -> raise "integration publish failed: #{inspect(reason)}"
    end
  end

  @doc """
  Every published integration event known to registered publishers.
  """
  @spec catalog() :: [map()]
  def catalog do
    publishers()
    |> Enum.flat_map(fn handler ->
      Code.ensure_loaded(handler)
      handler.__integration_events__()
    end)
    |> Enum.uniq_by(& &1.routing_key)
    |> Enum.sort_by(& &1.routing_key)
  end

  # Publishers are domain handlers tagged by `Dobro.App.IntegrationEventPublisher`.
  defp publishers do
    Dobro.Config.adapter_registry!().resolve_all(EventHandler, for: [integration: true])
  end

  @doc """
  Topic prefixes for handlers that subscribe to every event from a BC.

  Each entry is `topic.#`.
  """
  @spec prefixes() :: [String.t()]
  def prefixes do
    catalog()
    |> Enum.map(& &1.topic)
    |> Enum.uniq()
    |> Enum.map(&(&1 <> ".#"))
    |> Enum.sort()
  end
end
