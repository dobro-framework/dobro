defmodule Dobro.Runtime.Transport.Postgres.Poller do
  @moduledoc """
  Delivers one subscription from the Postgres outbox.

  Each poll takes the subscription's `ActorLock`, reads a batch after the
  cursor in commit-safe order, and delivers it in order. Rows another
  subscription's pattern would take (integration) only move the cursor. A
  failed delivery stops the batch, so later rows wait; a stale cursor (another
  node delivered first) reads again.
  """

  use GenServer

  require Logger

  alias Dobro.Runtime.{ActorLock, Delivery, Events, Subscription}

  @refresh_interval_ms 60_000
  @batch 50
  @drain_loops 50

  def child_spec(%Subscription{} = subscription) do
    %{
      id: {__MODULE__, subscription.log, subscription.handler, subscription.key},
      start: {__MODULE__, :start_link, [subscription]}
    }
  end

  def start_link(%Subscription{} = subscription) do
    GenServer.start_link(__MODULE__, subscription, name: via(subscription))
  end

  @doc "The registry key a poller is found by (`Dobro.Runtime.OutboxListener` wakes it)."
  def key(%Subscription{} = subscription),
    do: {:event_poller, subscription.log, subscription.handler, subscription.key}

  def via(subscription), do: Dobro.Runtime.ActorRegistry.via(key(subscription))

  @doc """
  Asks the running poller to deliver what is waiting. A poller that is not
  running here (another node holds the lock, or none started) is skipped.
  """
  def drain(subscription, timeout) do
    GenServer.call(via(subscription), :drain, timeout)
    :ok
  catch
    :exit, _ -> :ok
  end

  @doc """
  Delivers what is waiting in the caller, including rows its own open
  transaction wrote. For the manual mode used by tests.
  """
  def drain_inline(%Subscription{} = subscription) do
    loop(fn -> poll_once(subscription, include_own: true) end, @drain_loops)
    :ok
  end

  # Polls once at start, for rows committed while no poller was running.
  @impl GenServer
  def init(subscription) do
    send(self(), :notify)
    {:ok, schedule(%{subscription: subscription, timer: nil})}
  end

  @impl GenServer
  def handle_info(message, state) when message in [:poll, :notify] do
    flush_notify()

    if run(state.subscription) == :more, do: send(self(), :notify)

    state = if message == :poll, do: schedule(state), else: state
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl GenServer
  def handle_call(:drain, _from, state) do
    {:reply, run(state.subscription), state}
  end

  defp run(subscription) do
    loop(fn -> locked(subscription, fn -> poll_once(subscription, []) end) end, @drain_loops)
  end

  defp loop(_poll, 0), do: :more

  defp loop(poll, remaining) do
    case poll.() do
      :more -> loop(poll, remaining - 1)
      _idle_or_error -> :ok
    end
  end

  defp locked(subscription, fun) do
    key = key(subscription)

    case ActorLock.try_acquire(key, self()) do
      :ok ->
        try do
          fun.()
        after
          ActorLock.release(key)
        end

      {:error, :locked} ->
        :idle

      {:error, reason} ->
        Logger.warning("event poller lock failed: #{inspect(reason)}")
        :idle
    end
  end

  defp poll_once(subscription, read_opts) do
    ports = Events.ports(subscription.log)
    {outbox, outbox_opts} = ports.outbox
    {:ok, cursor} = outbox.ensure_cursor(subscription, outbox_opts)

    case outbox.read(subscription, cursor, @batch, Keyword.merge(outbox_opts, read_opts)) do
      [] ->
        :idle

      messages ->
        lag(subscription, messages)

        case walk(subscription, ports, cursor, cursor, messages) do
          :ok -> if length(messages) == @batch, do: :more, else: :idle
          :stale -> :more
          :error -> :error
        end
    end
  rescue
    exception ->
      Logger.warning(
        "event poller #{inspect(subscription.handler)} on #{subscription.key} failed: " <>
          Exception.message(exception)
      )

      :error
  end

  # `expected` is the stored cursor; `skipped` is past rows this subscription
  # does not take. Delivering a row moves the cursor from `expected` to it,
  # which passes the skipped rows too.
  defp walk(subscription, ports, expected, skipped, []) do
    {outbox, outbox_opts} = ports.outbox

    case outbox.advance(subscription, expected, skipped, outbox_opts) do
      :ok -> :ok
      :stale -> :stale
    end
  end

  defp walk(subscription, ports, expected, skipped, [message | rest]) do
    if Events.matches?(subscription, message) do
      case deliver(subscription, ports, expected, message) do
        :ok ->
          walk(subscription, ports, message.cursor, message.cursor, rest)

        {:dead_letter, _reason} ->
          walk(subscription, ports, message.cursor, message.cursor, rest)

        :stale ->
          :stale

        {:error, _reason} ->
          # Rows skipped before the failure can still be passed.
          _ = walk(subscription, ports, expected, skipped, [])
          :error
      end
    else
      walk(subscription, ports, expected, message.cursor, rest)
    end
  end

  defp deliver(subscription, ports, expected, message) do
    {outbox, outbox_opts} = ports.outbox

    Delivery.run(subscription, message,
      advance: fn -> outbox.advance(subscription, expected, message.cursor, outbox_opts) end,
      record_failure: fn reason -> outbox.record_failure(subscription, reason, outbox_opts) end,
      inbox: ports.inbox,
      dead_letters: ports.dead_letters
    )
  end

  defp lag(subscription, [%{inserted_at: inserted_at} | _]) do
    lag_ms =
      case inserted_at do
        %DateTime{} -> DateTime.diff(DateTime.utc_now(), inserted_at, :millisecond)
        %NaiveDateTime{} -> NaiveDateTime.diff(NaiveDateTime.utc_now(), inserted_at, :millisecond)
        _ -> nil
      end

    if lag_ms do
      :telemetry.execute([:dobro, :events, :lag], %{lag_ms: lag_ms}, %{
        log: subscription.log,
        handler: subscription.handler,
        key: subscription.key
      })
    end
  end

  defp lag(_subscription, _messages), do: :ok

  defp flush_notify do
    receive do
      :notify -> flush_notify()
    after
      0 -> :ok
    end
  end

  defp schedule(state) do
    if is_reference(state.timer), do: Process.cancel_timer(state.timer)

    key =
      case state.subscription.log do
        :domain -> :domain_poll_interval_ms
        :integration -> :integration_poll_interval_ms
      end

    interval = Application.get_env(:dobro_runtime, key, @refresh_interval_ms)
    %{state | timer: Process.send_after(self(), :poll, interval)}
  end
end
