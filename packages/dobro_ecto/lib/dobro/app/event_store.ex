defmodule Dobro.App.EventStore do
  @moduledoc """
  Append-only domain event store backed by PostgreSQL.

  Configure the schema prefix via `config :dobro_ecto, :event_store_schema, "event_store"`.
  """

  import Ecto.Query

  alias Dobro.App.Auth.TenantContext
  alias Dobro.App.DomainEventCodec
  alias Dobro.Error
  alias Dobro.Infra.Data.DomainEventRecordSchema
  alias Dobro.Infra.Repo
  alias Dobro.Tenant

  @doc """
  Builds a stream name for an aggregate instance.

  Normalizes the tenant first so id-only and identifier-only access paths share
  one stream partition. A scalar identity names the aggregate's single
  identity field, so `5` and `%{id: 5}` are one stream.
  """
  @spec stream_id(module(), term(), term()) :: String.t()
  def stream_id(aggregate_module, tenant, identity) do
    [
      aggregate_module.__stream_name__(),
      tenant_partition(tenant),
      identity_identifier(aggregate_module, identity)
    ]
    |> Enum.join("/")
  end

  @doc """
  The stream of a loaded or saved aggregate: its identity fields
  (`__identity_fields__/0`) read from the struct, under the tenant's partition.

  Both persistence strategies name the stream this way, so an aggregate that
  moves from `:stateful` with `event_store: true` to `:event_sourced` replays
  the history it kept.
  """
  @spec aggregate_stream_id(struct(), term()) :: String.t()
  def aggregate_stream_id(%module{} = aggregate, tenant) do
    identity = Map.new(identity_fields(module), &{&1, Map.get(aggregate, &1)})
    stream_id(module, tenant, identity)
  end

  @doc """
  Appends enriched domain events to a stream inside the current transaction.

  Each row holds one event's parts (`event_id`, `event_type`, `payload`,
  `metadata`) with its `version` as `event_number`, and the tenant and time
  promoted from the metadata. The payload is stored in its journal form
  (`Dobro.App.DataTransfer.Journal`): a `Dobro.Domain.Secret` as nil. Conflicts on the unique `(stream_name,
  event_number)` index return `{:error, :concurrent_modification}`.
  """
  @spec append(String.t(), [struct()]) :: :ok | {:error, term()}
  def append(stream_name, events) when is_list(events) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:microsecond)

    rows =
      Enum.map(events, fn event ->
        encoded = DomainEventCodec.encode_for_journal(event)
        metadata = encoded["metadata"] || %{}

        %{
          event_id: Map.fetch!(encoded, "id"),
          stream_name: stream_name,
          event_number: Map.fetch!(event, :version),
          event_type: encoded["event_type"],
          payload: encoded["payload"],
          metadata: encoded["metadata"],
          tenant_id: Map.get(metadata, :tenant_id),
          occurred_at: Map.get(metadata, :occurred_at),
          inserted_at: now
        }
      end)

    case Repo.insert_all(DomainEventRecordSchema, rows, prefix: schema_prefix()) do
      {count, _} when count == length(rows) ->
        :ok

      _ ->
        {:error, :event_store_append_failed}
    end
  rescue
    e in Postgrex.Error ->
      if unique_violation?(e) do
        {:error, Error.new(:concurrent_modification)}
      else
        reraise e, __STACKTRACE__
      end

    e in Ecto.ConstraintError ->
      if unique_violation?(e) do
        {:error, Error.new(:concurrent_modification)}
      else
        reraise e, __STACKTRACE__
      end
  end

  defp unique_violation?(%Postgrex.Error{postgres: %{code: :unique_violation}}), do: true

  defp unique_violation?(%Ecto.ConstraintError{type: :unique}), do: true

  defp unique_violation?(_), do: false

  @doc """
  Reads all events for a stream ordered by event number.
  """
  @spec read_stream(String.t()) :: [struct()]
  def read_stream(stream_name) do
    DomainEventRecordSchema
    |> where([event], event.stream_name == ^stream_name)
    |> order_by([event], asc: event.event_number)
    |> Repo.all(prefix: schema_prefix())
    |> Enum.map(&decode_record/1)
  end

  defp schema_prefix do
    Application.get_env(:dobro_ecto, :event_store_schema, "event_store")
  end

  @doc """
  Replays a stream into aggregate state.
  """
  @spec replay(module(), String.t()) :: {:ok, struct() | nil} | {:error, term()}
  def replay(aggregate_module, stream_name) do
    events = read_stream(stream_name)

    if events == [] do
      {:ok, nil}
    else
      events
      |> Enum.reduce_while({:ok, struct(aggregate_module, version: 0)}, fn event,
                                                                           {:ok, aggregate} ->
        case aggregate_module.apply(aggregate, event) do
          {:ok, next_aggregate} -> {:cont, {:ok, next_aggregate}}
          {:error, error} -> {:halt, {:error, error}}
          other -> {:halt, {:error, other}}
        end
      end)
    end
  end

  # The row's parts, reassembled into what the codec wrote.
  defp decode_record(%DomainEventRecordSchema{} = record) do
    DomainEventCodec.decode(%{
      "event_type" => record.event_type,
      "id" => record.event_id,
      "version" => record.event_number,
      "metadata" => record.metadata,
      "payload" => record.payload
    })
  end

  defp tenant_partition(%Dobro.App.Auth.GlobalContext{}), do: "global"

  defp tenant_partition(%TenantContext{} = tenant), do: Tenant.partition_key!(tenant)

  defp tenant_partition(tenant) when is_map(tenant) do
    Tenant.partition_key!(TenantContext.new(tenant))
  end

  defp tenant_partition(tenant) do
    raise ArgumentError,
          "a stream needs a tenant or %GlobalContext{}, got: #{inspect(tenant)}"
  end

  defp identity_identifier(_aggregate_module, nil), do: "none"

  defp identity_identifier(_aggregate_module, identity) when is_map(identity),
    do: Dobro.Domain.Identity.key(identity)

  defp identity_identifier(aggregate_module, scalar) do
    case identity_fields(aggregate_module) do
      [field] -> Dobro.Domain.Identity.key(%{field => scalar})
      _ -> Dobro.Domain.Identity.key(scalar)
    end
  end

  defp identity_fields(aggregate_module) do
    if function_exported?(aggregate_module, :__identity_fields__, 0),
      do: aggregate_module.__identity_fields__(),
      else: [:id]
  end
end
