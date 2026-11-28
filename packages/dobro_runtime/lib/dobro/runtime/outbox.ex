defmodule Dobro.Runtime.Outbox do
  @moduledoc """
  Port for the store events are staged in, in the transaction that produced them.

  `stage/4` is what every outbox does. A transport that reads the outbox
  itself (the Postgres transport, or an app relay to a broker) also needs the
  reader callbacks, which keep each subscription's cursor.

  A message read from the outbox is a map with:

  - `:cursor` — the position after which the next read starts
  - `:event_id` — the event's id as a string (inbox and dead letters)
  - `:event` — what the handler receives
  - `:routing_key` — integration events only
  - `:payload` — a JSON-safe copy for a dead letter
  - `:inserted_at`
  """

  alias Dobro.Runtime.{Events, Subscription}

  @type cursor :: {non_neg_integer(), non_neg_integer()}
  @type message :: %{
          required(:cursor) => cursor(),
          required(:event_id) => String.t(),
          required(:event) => term(),
          required(:payload) => map(),
          optional(atom()) => term()
        }

  @callback stage(Events.log(), [term()], map(), keyword()) :: :ok | {:error, term()}
  @callback transactional?(keyword()) :: boolean()
  @callback validate_opts!(keyword()) :: :ok

  @callback read(Subscription.t(), cursor(), pos_integer(), keyword()) :: [message()]
  @callback ensure_cursor(Subscription.t(), keyword()) :: {:ok, cursor()}
  @callback advance(Subscription.t(), cursor(), cursor(), keyword()) :: :ok | :stale
  @callback record_failure(Subscription.t(), term(), keyword()) :: non_neg_integer()
  @callback purge(Events.log(), [Subscription.t()], keyword()) :: {:ok, non_neg_integer()}
  @callback oldest_write_transaction(keyword()) :: map() | nil

  @optional_callbacks validate_opts!: 1,
                      read: 4,
                      ensure_cursor: 2,
                      advance: 4,
                      record_failure: 3,
                      purge: 3,
                      oldest_write_transaction: 1

  @reader_callbacks [read: 4, ensure_cursor: 2, advance: 4, record_failure: 3]

  @doc """
  Stages events in the configured outbox of `log`.

  `context` is per log: a domain stage passes `:stream_name` and
  `:partition_key`; integration events carry their own fields.
  """
  @spec stage(Events.log(), [term()], map()) :: :ok | {:error, term()}
  def stage(_log, [], _context), do: :ok

  def stage(log, events, context) when is_list(events) do
    {outbox, opts} = Events.config!(log).outbox
    outbox.stage(log, events, context, opts)
  end

  @doc "Whether staging in `log`'s outbox must share the business transaction."
  @spec transactional?(Events.log()) :: boolean()
  def transactional?(log) do
    {outbox, opts} = Events.config!(log).outbox
    outbox.transactional?(opts)
  end

  @doc "Whether `module` implements the reader callbacks."
  @spec reader?(module()) :: boolean()
  def reader?(module) do
    Code.ensure_loaded(module)
    Enum.all?(@reader_callbacks, fn {name, arity} -> function_exported?(module, name, arity) end)
  end
end
