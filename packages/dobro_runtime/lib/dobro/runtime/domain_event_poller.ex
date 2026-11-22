defmodule Dobro.Runtime.DomainEventPoller do
  @moduledoc """
  Delivers one domain-event stream to one handler from `shared.domain_event_outbox`.

  A committed insert notifies this poller. The timer is only a refresh for a
  notification that was missed, including rows written while this process was
  down. The cursor is `(inserted_at, id)`. A handler that has not run starts at
  the beginning of the stream. A row is deleted only after every handler cursor
  for that stream has passed it.
  """

  use GenServer

  import Ecto.Query

  require Logger

  alias Dobro.App.DomainEventCodec
  alias Dobro.Infra.Data.DomainEventOutboxSchema
  alias Dobro.Infra.Data.IntegrationOutbox
  alias Dobro.Infra.Repo
  alias Dobro.Ports.EventHandler
  alias Dobro.Runtime.ActorLock
  alias Dobro.Runtime.Integration.Delivery

  @refresh_interval_ms 60_000
  @batch 20
  @drain_loops 50

  def start_link(opts) do
    handler = Keyword.fetch!(opts, :handler)
    stream = Keyword.fetch!(opts, :stream)
    GenServer.start_link(__MODULE__, opts, name: via(handler, stream))
  end

  def via(handler, stream) do
    Dobro.Runtime.ActorRegistry.via({:domain_poller, handler, stream})
  end

  @doc """
  Processes pending events for one handler (each of its streams) before
  returning. A projection wait calls this, so the rows its command committed
  are applied before it starts waiting for `projection_updated`.
  """
  def drain(handler) do
    for stream <- streams(handler) do
      try do
        GenServer.call(via(handler, stream), :drain, 15_000)
      catch
        # Not running here (no runtime, or another node's).
        :exit, _ -> :ok
      end
    end

    :ok
  end

  @doc """
  Processes pending events on every domain poller before returning.

  For tests that need every projection current.
  """
  def drain_all do
    case Process.whereis(Dobro.Runtime.EventHandlerSupervisor) do
      nil ->
        :ok

      _pid ->
        for {_, pid, _, _} <- Supervisor.which_children(Dobro.Runtime.EventHandlerSupervisor),
            is_pid(pid) do
          try do
            GenServer.call(pid, :drain, 15_000)
          catch
            :exit, _ -> :ok
          end
        end

        :ok
    end
  end

  @impl GenServer
  def init(opts) do
    state = opts |> Map.new() |> Map.merge(%{timer: nil, subscribed?: false})
    {:ok, schedule(state)}
  end

  @impl GenServer
  def handle_info(message, state) when message in [:poll, :notify] do
    flush_notify()

    {result, state} = drain(state, @drain_loops)
    if result == :more, do: send(self(), :notify)

    state = if message == :poll, do: schedule(state), else: state
    {:noreply, state}
  end

  @impl GenServer
  def handle_call(:drain, _from, state) do
    {result, state} = drain(state, @drain_loops)
    {:reply, result, state}
  end

  # Each loop delivers one batch; a full batch may mean more are waiting.
  defp drain(state, 0), do: {:more, state}

  defp drain(state, remaining) do
    case safe_poll(state) do
      {:ok, state} -> drain(state, remaining - 1)
      {_idle_or_error, state} -> {:ok, state}
    end
  end

  defp flush_notify do
    receive do
      :notify -> flush_notify()
    after
      0 -> :ok
    end
  end

  defp safe_poll(state) do
    poll(state)
  rescue
    error ->
      Logger.warning("domain poller failed: #{Exception.message(error)}")
      {:error, state}
  catch
    kind, reason ->
      Logger.warning("domain poller failed: #{inspect({kind, reason})}")
      {:error, state}
  end

  defp poll(%{handler: handler, stream: stream} = state) do
    key = {:domain_poller, handler, stream}

    case ActorLock.try_acquire(key, self()) do
      :ok ->
        try do
          deliver(ensure_subscription(state))
        after
          ActorLock.release(key)
        end

      _ ->
        {:idle, state}
    end
  end

  # Once per process, unless its row goes away.
  defp ensure_subscription(%{subscribed?: true} = state), do: state

  defp ensure_subscription(%{handler: handler, stream: stream} = state) do
    Repo.transaction(fn ->
      IntegrationOutbox.ensure_subscription(handler, "domain", stream, nil)
    end)

    %{state | subscribed?: true}
  end

  defp deliver(%{handler: handler, stream: stream} = state, recreate? \\ true) do
    case IntegrationOutbox.get_subscription(to_string(handler), "domain", stream) do
      # Its row went away (e.g. a reset): subscribe again, once.
      nil when recreate? ->
        deliver(ensure_subscription(%{state | subscribed?: false}), false)

      nil ->
        {:idle, state}

      subscription ->
        case next_rows(stream, subscription) do
          [] -> {:idle, state}
          rows -> {walk(handler, stream, rows), state}
        end
    end
  end

  defp next_rows(stream, subscription) do
    base =
      DomainEventOutboxSchema
      |> where([row], row.stream_name == ^stream)
      |> order_by([row], asc: row.inserted_at, asc: row.id)
      |> limit(@batch)

    base =
      case subscription.last_inserted_at do
        nil ->
          base

        at ->
          id = subscription.last_event_id

          where(
            base,
            [row],
            row.inserted_at > ^at or (row.inserted_at == ^at and row.id > ^id)
          )
      end

    Repo.all(base)
  end

  # Delivers the batch in order, stopping at the first failure (its row is
  # retried next time). Rows every handler has passed are purged once.
  defp walk(handler, stream, rows) do
    {result, delivered} =
      Enum.reduce_while(rows, {:ok, 0}, fn row, {:ok, delivered} ->
        case deliver_row(handler, stream, row) do
          :ok -> {:cont, {:ok, delivered + 1}}
          :error -> {:halt, {:error, delivered}}
        end
      end)

    if delivered > 0, do: purge_passed(stream)
    result
  end

  defp deliver_row(handler, stream, row) do
    event = DomainEventCodec.decode(row.event_payload)

    result =
      Delivery.run(handler, event,
        transaction: &transaction/2,
        advance: fn ->
          IntegrationOutbox.advance_domain(handler, stream, row.inserted_at, row.id)
        end,
        record_failure: fn reason ->
          IntegrationOutbox.record_failure(handler, "domain", stream, reason)
        end,
        dead_letter: fn event, reason ->
          Dobro.Infra.Data.IntegrationOutbox.dead_letter(
            handler,
            stream,
            %{
              id: row.id,
              payload: Map.from_struct(event)
            },
            reason
          )
        end
      )

    if result == :ok or match?({:dead_letter, _}, result), do: :ok, else: :error
  end

  defp purge_passed(stream) do
    handlers = handlers_for(stream)

    cursors =
      Enum.map(handlers, fn handler ->
        IntegrationOutbox.get_subscription(to_string(handler), "domain", stream)
      end)

    if Enum.all?(cursors, &match?(%{last_inserted_at: at} when not is_nil(at), &1)) do
      {min_at, min_id} =
        cursors
        |> Enum.map(&{&1.last_inserted_at, &1.last_event_id})
        |> Enum.min()

      DomainEventOutboxSchema
      |> where([row], row.stream_name == ^stream)
      |> where(
        [row],
        row.inserted_at < ^min_at or (row.inserted_at == ^min_at and row.id <= ^min_id)
      )
      |> Repo.delete_all()
    end

    :ok
  end

  defp handlers_for(stream) do
    EventHandler.all()
    |> Enum.filter(fn handler -> stream in streams(handler) end)
  end

  @doc false
  def streams(handler) do
    Code.ensure_loaded(handler)

    cond do
      function_exported?(handler, :__stream_names__, 0) -> handler.__stream_names__()
      function_exported?(handler, :__stream_name__, 0) -> [handler.__stream_name__()]
      true -> []
    end
  end

  defp transaction(fun, opts) do
    Repo.transaction(
      fn ->
        case fun.() do
          :ok -> :ok
          {:ok, effects} -> {:ok, effects}
          {:error, reason} -> Repo.repo().rollback(reason)
        end
      end,
      opts
    )
  end

  defp schedule(state) do
    if is_reference(state[:timer]), do: Process.cancel_timer(state.timer)

    interval =
      Application.get_env(:dobro_runtime, :domain_poll_interval_ms, @refresh_interval_ms)

    %{state | timer: Process.send_after(self(), :poll, interval)}
  end
end
