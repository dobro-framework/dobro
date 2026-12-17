defmodule Dobro.App.Command.Strategy do
  @moduledoc """
  Resolved command execution, persistence, and event delivery strategies.

  Strategies are resolved from handle options, handler options, the aggregate's
  own declaration (`use Dobro.Domain.Aggregate, persistence_strategy: …,
  event_store: …`), application config, and hardcoded defaults.

  `persistence_strategy` says where state comes from (`:stateful` loads and
  saves the row, `:event_sourced` appends and replays); `event_store` says
  whether the aggregate's events are journaled in the event store. The two are
  orthogonal: `:event_sourced` implies `event_store: true`, and `:stateful`
  with `event_store: true` saves the row and appends the events in one
  transaction, so a stateful aggregate keeps its history and can move to
  event sourcing later by changing one word. The journal setting travels to
  the persistence module as its opts: `{Stateful, [event_store: true]}`.
  """

  alias Dobro.App.Command.{
    EventDeliveryStrategy,
    ExecutionStrategy,
    PersistenceStrategy
  }

  @strategy_keys [
    :execution_strategy,
    :persistence_strategy,
    :event_store,
    :event_delivery_strategy
  ]

  defstruct execution: nil,
            persistence: nil,
            event_delivery: nil,
            after_persist: nil

  @type after_persist :: (term(), term() -> :ok | {:ok, term()} | {:error, term()}) | nil

  @type t :: %__MODULE__{
          execution: {module(), keyword()},
          persistence: {module(), keyword()},
          event_delivery: {module(), keyword()},
          after_persist: after_persist()
        }

  @doc """
  Resolves all three strategies for a command handle.

  `handler_module` may be `nil` when handler-level overrides are not needed.
  `handle_opts` are the options passed to `handle/3`. `aggregate_module` is the
  aggregate the command runs on; its `persistence_strategy:` and `event_store:`
  declarations sit between the handler's options and application config.

  Optional `after_persist: fun/2` runs after successful WriteRepo persist with
  `(unit_of_work, tenant)`. When persist is transactional, Commit runs it in the
  same database transaction as persist (and outbox stage, when applicable).

  Raises when `:event_sourced` is combined with `event_store: false`: an
  event-sourced aggregate is its events.
  """
  @spec resolve(module() | nil, keyword(), module() | nil) :: t()
  def resolve(handler_module \\ nil, handle_opts \\ [], aggregate_module \\ nil) do
    handler_opts = handler_strategy_opts(handler_module)

    merged_opts =
      aggregate_strategy_opts(aggregate_module)
      |> Keyword.merge(handler_opts)
      |> Keyword.merge(handle_opts)

    persistence = PersistenceStrategy.resolve(lookup(:persistence_strategy, merged_opts))

    %__MODULE__{
      execution: ExecutionStrategy.resolve(lookup(:execution_strategy, merged_opts)),
      persistence: put_event_store(persistence, configured(:event_store, merged_opts)),
      event_delivery:
        EventDeliveryStrategy.resolve(lookup(:event_delivery_strategy, merged_opts)),
      after_persist: Keyword.get(merged_opts, :after_persist)
    }
  end

  # An event-sourced aggregate is its events: the journal is implied, and
  # declining it (an explicit false) is a contradiction. Any other persistence
  # module is told whether to journal through its opts, the default being not
  # to; an explicit `{module, opts}` keeps its own `event_store:`.
  defp put_event_store({PersistenceStrategy.EventSourced, _opts} = persistence, event_store)
       when event_store in [nil, true],
       do: persistence

  defp put_event_store({PersistenceStrategy.EventSourced, _opts}, false) do
    raise ArgumentError,
          "persistence_strategy: :event_sourced cannot be combined with event_store: false"
  end

  defp put_event_store({module, opts}, nil),
    do: {module, Keyword.put_new(opts, :event_store, default(:event_store))}

  defp put_event_store({module, opts}, event_store) when is_boolean(event_store),
    do: {module, Keyword.put_new(opts, :event_store, event_store)}

  defp put_event_store(_persistence, event_store) do
    raise ArgumentError, "event_store must be true or false, got: #{inspect(event_store)}"
  end

  # The value set for `key` at any level, or nil when none sets it.
  defp configured(key, opts) do
    if Keyword.has_key?(opts, key),
      do: Keyword.fetch!(opts, key),
      else: Application.get_env(:dobro_cqrs, key)
  end

  @doc false
  def strategy_keys, do: @strategy_keys

  @doc false
  def aggregate_strategy_opts(nil), do: []

  def aggregate_strategy_opts(aggregate_module) do
    [
      persistence_strategy: declared(aggregate_module, :__persistence_strategy__),
      event_store: declared(aggregate_module, :__event_store__)
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp declared(aggregate_module, fun) do
    if Code.ensure_loaded?(aggregate_module) and function_exported?(aggregate_module, fun, 0),
      do: apply(aggregate_module, fun, []),
      else: nil
  end

  @doc false
  def handler_strategy_opts(nil), do: []

  def handler_strategy_opts(handler_module) do
    if function_exported?(handler_module, :__handler_strategy_opts__, 0) do
      handler_module.__handler_strategy_opts__()
    else
      []
    end
  end

  @doc false
  @spec lookup(atom(), keyword()) :: term()
  def lookup(key, opts) do
    cond do
      Keyword.has_key?(opts, key) ->
        Keyword.fetch!(opts, key)

      not is_nil(Application.get_env(:dobro_cqrs, key)) ->
        Application.get_env(:dobro_cqrs, key)

      true ->
        default(key)
    end
  end

  defp default(:execution_strategy), do: :actor_when_identified
  defp default(:persistence_strategy), do: :stateful
  defp default(:event_store), do: false
  defp default(:event_delivery_strategy), do: :none
end
