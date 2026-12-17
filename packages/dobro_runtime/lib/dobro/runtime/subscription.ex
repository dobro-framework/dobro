defmodule Dobro.Runtime.Subscription do
  @moduledoc """
  One handler reading one domain stream or one integration pattern.

  - `log` is `:domain` or `:integration`.
  - `key` is the stream name (domain) or the routing-key pattern (integration).
  - `concurrency` is how many events of this subscription may be handled at
    once. The core Postgres transport supports only `1`.
  - `start` is where a subscription with no cursor yet begins: `:end` (the
    default) skips what is already in the outbox, `:retained` replays it.
  - `ack` is the handler's ack mode: `:with_work` or `:after_success`.
  """

  @enforce_keys [:handler, :log, :key]
  defstruct [:handler, :log, :key, concurrency: 1, start: :end, ack: :with_work]

  @type log :: :domain | :integration
  @type t :: %__MODULE__{
          handler: module(),
          log: log(),
          key: String.t(),
          concurrency: pos_integer(),
          start: :end | :retained,
          ack: :with_work | :after_success
        }

  @doc "The handler as stored in cursor, inbox and dead-letter rows: its module name, as `inspect/1` spells it."
  @spec handler_name(t()) :: String.t()
  def handler_name(%__MODULE__{handler: handler}), do: inspect(handler)

  @doc "The log as stored in cursor, inbox and dead-letter rows."
  @spec log_name(t() | log()) :: String.t()
  def log_name(%__MODULE__{log: log}), do: Atom.to_string(log)
  def log_name(log) when log in [:domain, :integration], do: Atom.to_string(log)
end
