defmodule Dobro.Runtime.Inbox.None do
  @moduledoc """
  No inbox: every delivery is treated as new.

  For transports that never deliver an event twice, such as the core Postgres
  transport, whose cursor moves in the handler's transaction.
  """

  @behaviour Dobro.Runtime.Inbox

  @impl true
  def record(_subscription, _event_id, _opts), do: :new

  @impl true
  def prune(_log, _opts), do: {:ok, 0}

  @impl true
  def validate_opts!([]), do: :ok

  def validate_opts!(opts),
    do: raise(ArgumentError, ":none takes no options, got: #{inspect(opts)}")
end
