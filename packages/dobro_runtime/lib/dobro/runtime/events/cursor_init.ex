defmodule Dobro.Runtime.Events.CursorInit do
  @moduledoc """
  Creates the missing cursors of one log at boot, before its pollers start, so
  a new subscription's `start: :end` is the end of the log when the release
  started. It then exits (`:ignore`).

  A failure is logged, not raised: each poller also creates its cursor on its
  first poll.
  """

  use GenServer

  require Logger

  def start_link(log), do: GenServer.start_link(__MODULE__, log)

  @impl GenServer
  def init(log) do
    Dobro.Runtime.Events.init_cursors(log)
    :ignore
  rescue
    exception ->
      Logger.warning(
        "could not create #{log} event cursors at boot: #{Exception.message(exception)}"
      )

      :ignore
  end
end
