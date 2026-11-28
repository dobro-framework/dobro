defmodule Dobro.Runtime.Events.Pruner do
  @moduledoc """
  Prunes one log's outbox, inbox and dead letters every `prune_interval`
  (`Dobro.Runtime.Events.prune/1`). It takes `ActorLock` on `{:pruner, log}`,
  so one node prunes at a time.
  """

  use GenServer

  require Logger

  alias Dobro.Runtime.{ActorLock, Events}

  def start_link(log), do: GenServer.start_link(__MODULE__, log)

  @impl GenServer
  def init(log) do
    {:ok, schedule(%{log: log})}
  end

  @impl GenServer
  def handle_info(:prune, state) do
    key = {:pruner, state.log}

    case ActorLock.try_acquire(key, self()) do
      :ok ->
        try do
          Events.prune(state.log)
        rescue
          exception ->
            Logger.warning("pruning #{state.log} events failed: #{Exception.message(exception)}")
        after
          ActorLock.release(key)
        end

      _ ->
        :ok
    end

    {:noreply, schedule(state)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp schedule(state) do
    Process.send_after(self(), :prune, Events.config!(state.log).prune_interval)
    state
  end
end
