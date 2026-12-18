defmodule Dobro.Runtime.Outbox.Postgres do
  @moduledoc """
  The outbox in Postgres: `shared.domain_event_outbox` and
  `shared.integration_event_outbox` (`Dobro.Ecto.Migrations.Events`).

  Options: `retention:` (required, milliseconds) is how long a row read by
  every subscription is kept before `purge/3` deletes it.

  ## Commit-safe reads

  Each row's `xid` is the id of the transaction that wrote it. Reads order by
  `(xid, position)` (the domain log's position is its `id`) and only return
  rows whose transaction has finished: `xid < pg_snapshot_xmin(...)`. A row
  from a transaction that commits late therefore always sorts after the cursor
  that has passed its neighbours, and is never skipped.

  xids are shared by the whole server, so any older transaction that has
  written something, from any application on it, holds delivery back until it
  ends. `oldest_write_transaction/1` names it.

  `read/4` with `include_own: true` also returns rows written by the caller's
  own open transaction, for tests inside a sandbox transaction.

  ## Cursors

  Each subscription's cursor is a row in `shared.integration_subscriptions`.
  `advance/4` is a compare-and-set: it moves the cursor only from the position
  the caller read, so a delivery that lost a race rolls back instead of
  applying an event twice.
  """

  @behaviour Dobro.Runtime.Outbox

  import Ecto.Query

  alias Dobro.App.DomainEventCodec

  alias Dobro.Infra.Data.{
    DomainEventOutboxSchema,
    IntegrationEventOutboxSchema,
    IntegrationSubscriptionSchema,
    OutboxNotify
  }

  alias Dobro.Infra.Repo
  alias Dobro.Integration.Pattern
  alias Dobro.Runtime.Subscription

  @delete_batch 10_000

  @impl true
  def validate_opts!(opts) do
    case Keyword.get(opts, :retention) do
      ms when is_integer(ms) and ms >= 0 -> :ok
      nil -> raise ArgumentError, ":retention is required (milliseconds)"
      other -> raise ArgumentError, ":retention must be milliseconds, got: #{inspect(other)}"
    end
  end

  @impl true
  def transactional?(_opts), do: true

  @impl true
  def stage(log, events, context, _opts) do
    unless Repo.in_transaction?() do
      raise "Dobro outbox staging must run inside a transaction"
    end

    insert(log, events, context)
  end

  defp insert(:domain, events, %{stream_name: stream} = context) when is_binary(stream) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:microsecond)
    partition_key = Map.get(context, :partition_key)

    rows =
      Enum.map(events, fn event ->
        encoded = DomainEventCodec.encode(event)

        %{
          stream_name: stream,
          event_payload: encoded,
          partition_key: partition_key,
          inserted_at: now
        }
      end)

    case Repo.insert_all(DomainEventOutboxSchema, rows) do
      {count, _} when count == length(rows) ->
        OutboxNotify.domain(stream)
        :ok

      _ ->
        {:error, :outbox_stage_failed}
    end
  end

  # A duplicate id (the same event published again) is skipped.
  defp insert(:integration, events, _context) do
    rows = Enum.map(events, &integration_row/1)

    Repo.insert_all(IntegrationEventOutboxSchema, rows,
      on_conflict: :nothing,
      conflict_target: [:id]
    )

    rows
    |> Enum.map(& &1.routing_key)
    |> Enum.uniq()
    |> Enum.each(&OutboxNotify.integration/1)

    :ok
  end

  defp integration_row(event) when is_map(event) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)
    topic = Map.fetch!(event, :topic)
    event_name = Map.fetch!(event, :event_name)

    %{
      # A v7 id like every other (Dobro.Domain.Id); readers order by
      # (xid, position), never by this id.
      id: Map.get(event, :id) || Dobro.Domain.Id.generate(),
      topic: topic,
      event_name: event_name,
      routing_key: Pattern.routing_key(topic, event_name),
      payload: Map.get(event, :payload) || %{},
      causation_id: Map.get(event, :causation_id),
      correlation_id: Map.get(event, :correlation_id),
      partition_key: event |> Map.get(:partition_key) |> stringify(),
      subject_type: Map.get(event, :subject_type),
      subject_id: event |> Map.get(:subject_id) |> stringify(),
      occurred_at: cast_occurred_at!(Map.get(event, :occurred_at) || now),
      inserted_at: now
    }
  end

  @impl true
  def read(%Subscription{log: :domain, key: stream}, {xid, position}, limit, opts) do
    DomainEventOutboxSchema
    |> where([r], r.stream_name == ^stream)
    |> where([r], r.xid > ^xid or (r.xid == ^xid and r.id > ^position))
    |> visible(Keyword.get(opts, :include_own, false))
    |> order_by([r], asc: r.xid, asc: r.id)
    |> limit(^limit)
    |> Repo.all()
    |> Enum.map(&domain_message/1)
  end

  def read(%Subscription{log: :integration, key: pattern}, {xid, position}, limit, opts) do
    IntegrationEventOutboxSchema
    |> where([r], r.topic == ^Pattern.topic(pattern))
    |> where([r], r.xid > ^xid or (r.xid == ^xid and r.position > ^position))
    |> visible(Keyword.get(opts, :include_own, false))
    |> order_by([r], asc: r.xid, asc: r.position)
    |> limit(^limit)
    |> Repo.all()
    |> Enum.map(&integration_message/1)
  end

  defp visible(query, false) do
    where(
      query,
      [r],
      fragment("? < pg_snapshot_xmin(pg_current_snapshot())::text::bigint", r.xid)
    )
  end

  defp visible(query, true) do
    where(
      query,
      [r],
      fragment("? < pg_snapshot_xmin(pg_current_snapshot())::text::bigint", r.xid) or
        fragment("? = pg_current_xact_id_if_assigned()::text::bigint", r.xid)
    )
  end

  defp domain_message(row) do
    %{
      cursor: {row.xid, row.id},
      event_id: row.event_payload["id"] || to_string(row.id),
      event: DomainEventCodec.decode(row.event_payload),
      payload: row.event_payload,
      partition_key: row.partition_key,
      inserted_at: row.inserted_at
    }
  end

  defp integration_message(row) do
    event = %{
      id: row.id,
      topic: row.topic,
      event_name: row.event_name,
      routing_key: row.routing_key,
      payload: row.payload,
      causation_id: row.causation_id,
      correlation_id: row.correlation_id,
      partition_key: row.partition_key,
      subject_type: row.subject_type,
      subject_id: row.subject_id,
      occurred_at: row.occurred_at,
      position: row.position
    }

    %{
      cursor: {row.xid, row.position},
      event_id: row.id,
      event: event,
      routing_key: row.routing_key,
      payload: Map.delete(event, :position),
      partition_key: row.partition_key,
      inserted_at: row.inserted_at
    }
  end

  @impl true
  def ensure_cursor(%Subscription{} = subscription, _opts) do
    case cursor(subscription) do
      {:ok, cursor} ->
        {:ok, cursor}

      :none ->
        {xid, position} = start_cursor(subscription)
        now = DateTime.utc_now()

        row = %{
          handler_module: Subscription.handler_name(subscription),
          log: Subscription.log_name(subscription),
          pattern: subscription.key,
          last_xid: xid,
          last_position: position,
          failure_count: 0,
          inserted_at: now,
          updated_at: now
        }

        # A row without a cursor (or a race with another node) is filled only
        # if still empty, so an existing cursor is never moved.
        fill =
          from(s in IntegrationSubscriptionSchema,
            where: is_nil(s.last_position),
            update: [set: [last_xid: ^xid, last_position: ^position, updated_at: ^now]]
          )

        Repo.insert_all(IntegrationSubscriptionSchema, [row],
          on_conflict: fill,
          conflict_target: [:handler_module, :log, :pattern]
        )

        case cursor(subscription) do
          {:ok, cursor} -> {:ok, cursor}
          :none -> raise "could not create the cursor of #{inspect(subscription)}"
        end
    end
  end

  @doc "The subscription's cursor, or `:none` when it has not started."
  @spec cursor(Subscription.t()) :: {:ok, Dobro.Runtime.Outbox.cursor()} | :none
  def cursor(%Subscription{} = subscription) do
    subscription
    |> cursor_row()
    |> select([s], {s.last_xid, s.last_position})
    |> Repo.one()
    |> case do
      {xid, position} when is_integer(position) -> {:ok, {xid || 0, position}}
      _ -> :none
    end
  end

  @doc """
  Where a subscription with no cursor starts.

  `:end` is the last row whose transaction has finished (or that the caller's
  own open transaction wrote), so only later rows, including rows from
  transactions still open, are delivered. `:retained` is before every row
  still kept.
  """
  @spec start_cursor(Subscription.t()) :: Dobro.Runtime.Outbox.cursor()
  def start_cursor(%Subscription{start: :retained}), do: {0, 0}

  def start_cursor(%Subscription{log: :domain, key: stream}) do
    DomainEventOutboxSchema
    |> where([r], r.stream_name == ^stream)
    |> visible(true)
    |> order_by([r], desc: r.xid, desc: r.id)
    |> limit(1)
    |> select([r], {r.xid, r.id})
    |> Repo.one()
    |> Kernel.||({0, 0})
  end

  def start_cursor(%Subscription{log: :integration, key: pattern}) do
    IntegrationEventOutboxSchema
    |> where([r], r.topic == ^Pattern.topic(pattern))
    |> visible(true)
    |> order_by([r], desc: r.xid, desc: r.position)
    |> limit(1)
    |> select([r], {r.xid, r.position})
    |> Repo.one()
    |> Kernel.||({0, 0})
  end

  @impl true
  def advance(_subscription, cursor, cursor, _opts), do: :ok

  def advance(%Subscription{} = subscription, {expected_xid, expected}, {xid, position}, _opts) do
    {count, _} =
      subscription
      |> cursor_row()
      |> where([s], s.last_xid == ^expected_xid and s.last_position == ^expected)
      |> Repo.update_all(
        set: [
          last_xid: xid,
          last_position: position,
          failure_count: 0,
          last_error: nil,
          updated_at: DateTime.utc_now()
        ]
      )

    if count == 1, do: :ok, else: :stale
  end

  @impl true
  def record_failure(%Subscription{} = subscription, reason, _opts) do
    message = reason |> inspect() |> String.slice(0, 2000)

    case subscription
         |> cursor_row()
         |> select([s], s.failure_count)
         |> Repo.update_all(
           inc: [failure_count: 1],
           set: [last_error: message, updated_at: DateTime.utc_now()]
         ) do
      {1, [count]} -> count
      _ -> 1
    end
  end

  defp cursor_row(%Subscription{} = subscription) do
    handler = Subscription.handler_name(subscription)
    log = Subscription.log_name(subscription)
    key = subscription.key

    from(s in IntegrationSubscriptionSchema,
      where: s.handler_module == ^handler and s.log == ^log and s.pattern == ^key
    )
  end

  @doc """
  Deletes rows older than `retention:` that every subscription reading them
  has passed.

  A row is never deleted while a subscription with a cursor still has it to
  read. Only the given (registered) subscriptions with a cursor count: cursors
  left by a removed handler, and subscriptions that have not started, do not
  hold rows back. Rows no subscription reads go once they are past `retention`.
  """
  @impl true
  def purge(log, subscriptions, opts) do
    retention = Keyword.fetch!(opts, :retention)
    held = held_cursors(log, subscriptions)
    {:ok, purge_log(log, held, retention)}
  end

  defp purge_log(:domain, held, retention) do
    cutoff = NaiveDateTime.add(NaiveDateTime.utc_now(), -retention, :millisecond)
    base = where(DomainEventOutboxSchema, [r], r.inserted_at < ^cutoff)

    passed =
      Enum.reduce(held, 0, fn {stream, {xid, position}}, total ->
        query =
          base
          |> where([r], r.stream_name == ^stream)
          |> where([r], r.xid < ^xid or (r.xid == ^xid and r.id <= ^position))

        total + delete_batched(DomainEventOutboxSchema, :id, query)
      end)

    streams = Map.keys(held)
    unread = where(base, [r], r.stream_name not in ^streams)
    passed + delete_batched(DomainEventOutboxSchema, :id, unread)
  end

  defp purge_log(:integration, held, retention) do
    cutoff = DateTime.add(DateTime.utc_now(), -retention, :millisecond)
    base = where(IntegrationEventOutboxSchema, [r], r.inserted_at < ^cutoff)

    passed =
      Enum.reduce(held, 0, fn {topic, {xid, position}}, total ->
        query =
          base
          |> where([r], r.topic == ^topic)
          |> where([r], r.xid < ^xid or (r.xid == ^xid and r.position <= ^position))

        total + delete_batched(IntegrationEventOutboxSchema, :position, query)
      end)

    topics = Map.keys(held)
    unread = where(base, [r], r.topic not in ^topics)
    passed + delete_batched(IntegrationEventOutboxSchema, :position, unread)
  end

  # The lowest cursor of the subscriptions that read each stream (domain) or
  # topic (integration), counting only subscriptions that have a cursor.
  defp held_cursors(log, subscriptions) do
    registered = MapSet.new(subscriptions, &{Subscription.handler_name(&1), &1.key})
    log_name = Subscription.log_name(log)

    from(s in IntegrationSubscriptionSchema,
      where: s.log == ^log_name and not is_nil(s.last_position),
      select: {s.handler_module, s.pattern, s.last_xid, s.last_position}
    )
    |> Repo.all()
    |> Enum.filter(fn {handler, key, _, _} -> MapSet.member?(registered, {handler, key}) end)
    |> Enum.group_by(
      fn {_, key, _, _} -> group(log, key) end,
      fn {_, _, xid, position} -> {xid || 0, position} end
    )
    |> Map.new(fn {group, cursors} -> {group, Enum.min(cursors)} end)
    |> Map.delete(nil)
  end

  defp group(:domain, stream), do: stream
  defp group(:integration, pattern), do: Pattern.topic(pattern)

  defp delete_batched(schema, key, query) do
    ids = query |> select([r], field(r, ^key)) |> limit(@delete_batch)

    {count, _} =
      schema
      |> where([r], field(r, ^key) in subquery(ids))
      |> Repo.delete_all()

    if count == @delete_batch, do: count + delete_batched(schema, key, query), else: count
  end

  @impl true
  def oldest_write_transaction(_opts) do
    sql = """
    SELECT pid, application_name, state,
           (extract(epoch FROM now() - xact_start) * 1000)::bigint
      FROM pg_stat_activity
     WHERE backend_xid IS NOT NULL AND pid <> pg_backend_pid()
     ORDER BY xact_start ASC NULLS LAST
     LIMIT 1
    """

    case Repo.query(sql, [], log: false) do
      {:ok, %{rows: [[pid, application_name, state, age_ms]]}} ->
        %{pid: pid, application_name: application_name, state: state, age_ms: age_ms}

      _ ->
        nil
    end
  end

  defp stringify(nil), do: nil
  defp stringify(value), do: to_string(value)

  @doc false
  def cast_occurred_at!(%DateTime{} = value) do
    %{value | microsecond: {elem(value.microsecond, 0), 6}}
  end

  def cast_occurred_at!(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} ->
        cast_occurred_at!(datetime)

      {:error, reason} ->
        raise ArgumentError, "invalid occurred_at #{inspect(value)}: #{inspect(reason)}"
    end
  end

  def cast_occurred_at!(other) do
    raise ArgumentError, "invalid occurred_at: #{inspect(other)}"
  end
end
