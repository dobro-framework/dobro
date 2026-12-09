defmodule Dobro.Runtime.Events do
  @moduledoc """
  Delivery of domain and integration events: configuration, subscriptions,
  the processes that deliver them, and their maintenance.

  Each log is configured on its own, and every key is required:

      config :dobro_runtime,
        domain_events: [
          outbox: {:postgres, retention: :timer.hours(24 * 7)},
          transport: {:postgres, concurrency: 1},
          inbox: :none,
          dead_letters: {:postgres, retention: :timer.hours(24 * 90)},
          prune_interval: :timer.hours(1)
        ],
        integration_events: [...]

  - `outbox` stores staged events (`Dobro.Runtime.Outbox`).
  - `transport` delivers them to handlers (`Dobro.Runtime.Transport`). Its
    `mode: :manual` starts no processes; tests drain with `drain_all/0`.
  - `inbox` remembers handled event ids for transports that can deliver an
    event twice (`Dobro.Runtime.Inbox`); `:none` for those that cannot.
  - `dead_letters` keeps events a handler kept failing (`Dobro.Runtime.DeadLetters`).
  - `prune_interval` is how often the outbox, inbox and dead letters are pruned
    by their `retention`.

  The host application starts `child_specs/0` after its repo.
  """

  alias Dobro.Integration.Pattern
  alias Dobro.Runtime.{Delivery, Inbox, Outbox, Subscription, Transport}

  @logs [:domain, :integration]
  @config_keys %{domain: :domain_events, integration: :integration_events}
  @ports [:outbox, :transport, :inbox, :dead_letters]
  @drain_timeout 15_000

  @shortcuts %{
    outbox: %{postgres: Dobro.Runtime.Outbox.Postgres},
    transport: %{
      postgres: Dobro.Runtime.Transport.Postgres,
      kafka: {Dobro.Kafka.Transport, "dobro_kafka"},
      sqs: {Dobro.SQS.Transport, "dobro_sqs"}
    },
    inbox: %{none: Dobro.Runtime.Inbox.None, postgres: Dobro.Runtime.Inbox.Postgres},
    dead_letters: %{postgres: Dobro.Runtime.DeadLetters.Postgres}
  }

  @hints %{
    outbox: "{:postgres, retention: ms} or {module, opts}",
    transport: "{:postgres, concurrency: 1} or {module, opts}",
    inbox: ":none, {:postgres, retention: ms} or {module, opts}",
    dead_letters: "{:postgres, retention: ms} or {module, opts}",
    prune_interval: "milliseconds, e.g. :timer.hours(1)"
  }

  @type log :: Subscription.log()
  @type port_config :: {module(), keyword()}
  @type config :: %{
          outbox: port_config(),
          transport: port_config(),
          inbox: port_config(),
          dead_letters: port_config(),
          prune_interval: pos_integer()
        }

  @doc "The two logs."
  @spec logs() :: [log()]
  def logs, do: @logs

  @doc """
  The configuration of one log, with shortcuts resolved and options checked.

  Raises naming the missing or invalid key.
  """
  @spec config!(log()) :: config()
  def config!(log) when log in @logs do
    key = Map.fetch!(@config_keys, log)

    config =
      case Application.get_env(:dobro_runtime, key) do
        config when is_list(config) ->
          config

        nil ->
          raise ArgumentError,
                "config :dobro_runtime, #{inspect(key)} is required, with " <>
                  Enum.map_join(@ports ++ [:prune_interval], ", ", &inspect/1)

        other ->
          raise ArgumentError,
                "config :dobro_runtime, #{inspect(key)} must be a keyword list, got: #{inspect(other)}"
      end

    @ports
    |> Map.new(fn port -> {port, resolve!(key, port, config)} end)
    |> Map.put(:prune_interval, interval!(key, config))
  end

  defp resolve!(key, port, config) do
    value =
      case Keyword.fetch(config, port) do
        {:ok, value} when not is_nil(value) -> value
        _ -> raise ArgumentError, required_message(key, port)
      end

    {name, opts} =
      case value do
        {name, opts} when is_atom(name) and is_list(opts) ->
          {name, opts}

        name when is_atom(name) ->
          {name, []}

        _ ->
          raise ArgumentError, "#{path(key, port)} is invalid: #{inspect(value)}. " <> hint(port)
      end

    module = module!(key, port, name)

    if function_exported?(module, :validate_opts!, 1) do
      try do
        module.validate_opts!(opts)
      rescue
        error in ArgumentError ->
          reraise ArgumentError, [message: "#{path(key, port)}: #{error.message}"], __STACKTRACE__
      end
    end

    {module, opts}
  end

  defp module!(key, port, name) do
    case Map.get(@shortcuts[port], name) do
      {module, package} ->
        if Code.ensure_loaded?(module),
          do: module,
          else: raise(ArgumentError, "#{path(key, port)}: #{inspect(name)} requires #{package}")

      module when is_atom(module) and not is_nil(module) ->
        Code.ensure_loaded!(module)

      nil ->
        if Code.ensure_loaded?(name),
          do: name,
          else:
            raise(ArgumentError, "#{path(key, port)}: unknown #{inspect(name)}. " <> hint(port))
    end
  end

  defp interval!(key, config) do
    case Keyword.get(config, :prune_interval) do
      ms when is_integer(ms) and ms > 0 -> ms
      nil -> raise ArgumentError, required_message(key, :prune_interval)
      other -> raise ArgumentError, "#{path(key, :prune_interval)} is invalid: #{inspect(other)}"
    end
  end

  defp required_message(key, port), do: "#{path(key, port)} is required (#{@hints[port]})"
  defp path(key, port), do: "config :dobro_runtime, #{inspect(key)}, #{inspect(port)}"
  defp hint(port), do: "Expected #{@hints[port]}."

  @doc """
  The subscriptions of one log, from the registered handlers.

  Domain handlers subscribe to each of their streams; integration handlers to
  each of their patterns.
  """
  @spec subscriptions(log()) :: [Subscription.t()]
  def subscriptions(:domain) do
    {_transport, transport_opts} = config!(:domain).transport

    for handler <- Dobro.Ports.EventHandler.all(),
        stream <- streams(handler),
        do: subscription(handler, :domain, stream, transport_opts)
  end

  def subscriptions(:integration) do
    {_transport, transport_opts} = config!(:integration).transport

    for handler <- Dobro.Ports.IntegrationEventHandler.all(),
        pattern <- patterns(handler),
        do: subscription(handler, :integration, pattern, transport_opts)
  end

  defp subscription(handler, log, key, transport_opts) do
    Code.ensure_loaded(handler)

    %Subscription{
      handler: handler,
      log: log,
      key: key,
      concurrency:
        handler_value(handler, :__concurrency__) || Keyword.get(transport_opts, :concurrency, 1),
      start: handler_value(handler, :__start__) || :end,
      ack: Delivery.ack(handler)
    }
  end

  defp handler_value(handler, fun) do
    if function_exported?(handler, fun, 0), do: apply(handler, fun, []), else: nil
  end

  @doc "The domain streams a handler reads."
  @spec streams(module()) :: [String.t()]
  def streams(handler) do
    Code.ensure_loaded(handler)

    cond do
      function_exported?(handler, :__stream_names__, 0) -> handler.__stream_names__()
      function_exported?(handler, :__stream_name__, 0) -> [handler.__stream_name__()]
      true -> []
    end
  end

  @doc """
  The integration patterns a handler reads.

  A handler with no `__integration_patterns__/0` reads every topic prefix
  known when this is called.
  """
  @spec patterns(module()) :: [String.t()]
  def patterns(handler) do
    Code.ensure_loaded(handler)

    if function_exported?(handler, :__integration_patterns__, 0) do
      handler.__integration_patterns__()
    else
      Dobro.Integration.prefixes()
    end
  end

  @doc """
  The processes that deliver and maintain both logs, deduplicated by id.

  Checks each log's configuration and subscriptions first, and raises on a
  combination that cannot work.
  """
  @spec child_specs() :: [Supervisor.child_spec()]
  def child_specs do
    @logs
    |> Enum.flat_map(&log_child_specs/1)
    |> Enum.uniq_by(& &1.id)
  end

  defp log_child_specs(log) do
    config = config!(log)
    subscriptions = subscriptions(log)
    check!(log, config, subscriptions)

    {transport, transport_opts} = config.transport
    manual? = Keyword.get(transport_opts, :mode, :running) == :manual

    cursors =
      if not manual? and transport.reads_outbox?(transport_opts),
        do: [
          Supervisor.child_spec({Dobro.Runtime.Events.CursorInit, log},
            id: {Dobro.Runtime.Events.CursorInit, log}
          )
        ],
        else: []

    relays =
      if function_exported?(transport, :relay_child_specs, 2),
        do: transport.relay_child_specs(log, transport_opts),
        else: []

    pruner =
      if manual?,
        do: [],
        else: [
          Supervisor.child_spec({Dobro.Runtime.Events.Pruner, log},
            id: {Dobro.Runtime.Events.Pruner, log}
          )
        ]

    cursors ++ transport.child_specs(subscriptions, transport_opts) ++ relays ++ pruner
  end

  @doc false
  @spec check!(log(), config(), [Subscription.t()]) :: :ok
  def check!(log, config, subscriptions) do
    {transport, transport_opts} = config.transport
    {outbox, _} = config.outbox
    {inbox, _} = config.inbox
    key = inspect(Map.fetch!(@config_keys, log))

    if transport.reads_outbox?(transport_opts) and not Outbox.reader?(outbox) do
      raise ArgumentError,
            "config :dobro_runtime, #{key}: #{inspect(transport)} reads the outbox, " <>
              "but #{inspect(outbox)} does not implement the outbox reader callbacks"
    end

    if transport.redelivers?(transport_opts) and inbox == Inbox.None and
         Enum.any?(subscriptions, &(&1.ack == :with_work)) do
      raise ArgumentError,
            "config :dobro_runtime, #{key}: #{inspect(transport)} can deliver an event twice, " <>
              "so :with_work handlers need an inbox. Use an inbox, or `ack: :after_success`."
    end

    max = Transport.max_concurrency(transport, transport_opts)

    Enum.each(subscriptions, fn subscription ->
      unless subscription.start in [:end, :retained] do
        raise ArgumentError,
              "#{inspect(subscription.handler)}: start must be :end or :retained, got: #{inspect(subscription.start)}"
      end

      if not is_integer(subscription.concurrency) or subscription.concurrency < 1 or
           subscription.concurrency > max do
        raise ArgumentError,
              "#{inspect(subscription.handler)} sets concurrency: #{inspect(subscription.concurrency)}, " <>
                "but #{inspect(transport)} supports at most #{max}" <>
                if(max == 1, do: " (sharded concurrency is not available yet)", else: "")
      end
    end)

    :ok
  end

  @doc """
  Creates the cursor of every subscription that has none, from its `start`.

  Runs at boot before any poller, so `start: :end` means the end of the log
  when the release started. Tests run it in setup, before writing, because
  their cursor rows roll back with the test.
  """
  @spec init_cursors() :: :ok
  def init_cursors, do: Enum.each(@logs, &init_cursors/1)

  @spec init_cursors(log()) :: :ok
  def init_cursors(log) when log in @logs do
    {outbox, outbox_opts} = config!(log).outbox

    if Outbox.reader?(outbox) do
      Enum.each(subscriptions(log), &outbox.ensure_cursor(&1, outbox_opts))
    end

    :ok
  end

  @doc """
  Delivers what is waiting for one handler's subscriptions before returning.

  With a manual transport the events are delivered in the caller. A
  projection wait calls this before waiting for its acknowledgement.
  """
  @spec drain(module(), timeout()) :: :ok
  def drain(handler, timeout \\ @drain_timeout) do
    Enum.each(@logs, fn log ->
      case Enum.filter(subscriptions(log), &(&1.handler == handler)) do
        [] -> :ok
        subscriptions -> drain_subscriptions(log, subscriptions, timeout)
      end
    end)
  end

  @doc "Delivers what is waiting on every subscription of both logs."
  @spec drain_all(timeout()) :: :ok
  def drain_all(timeout \\ @drain_timeout) do
    # Domain first: its handlers publish the integration events.
    Enum.each(@logs, fn log -> drain_subscriptions(log, subscriptions(log), timeout) end)
  end

  defp drain_subscriptions(log, subscriptions, timeout) do
    {transport, transport_opts} = config!(log).transport
    transport.drain(subscriptions, transport_opts, timeout)
  end

  @doc """
  Prunes one log's outbox, inbox and dead letters by their `retention`.

  Returns the number of rows deleted from each.
  """
  @spec prune(log()) :: %{
          outbox: non_neg_integer(),
          inbox: non_neg_integer(),
          dead_letters: non_neg_integer()
        }
  def prune(log) when log in @logs do
    config = config!(log)
    {outbox, outbox_opts} = config.outbox
    {inbox, inbox_opts} = config.inbox
    {dead_letters, dead_letter_opts} = config.dead_letters

    counts = %{
      outbox:
        if(function_exported?(outbox, :purge, 3),
          do: count(outbox.purge(log, subscriptions(log), outbox_opts)),
          else: 0
        ),
      inbox: count(inbox.prune(log, inbox_opts)),
      dead_letters:
        if(function_exported?(dead_letters, :prune, 2),
          do: count(dead_letters.prune(log, dead_letter_opts)),
          else: 0
        )
    }

    :telemetry.execute([:dobro, :events, :prune], counts, %{log: log})
    counts
  end

  @doc """
  Discards one of `log`'s dead letters (a person decided it needs nothing
  more). `{:error, :not_supported}` when the log's dead-letter port can't.
  """
  @spec discard_dead_letter(log(), term()) :: :ok | {:error, :not_found | :not_supported}
  def discard_dead_letter(log, id) when log in @logs do
    {dead_letters, dead_letter_opts} = config!(log).dead_letters

    if function_exported?(dead_letters, :delete, 3),
      do: dead_letters.delete(log, id, dead_letter_opts),
      else: {:error, :not_supported}
  end

  defp count({:ok, count}) when is_integer(count), do: count
  defp count(_), do: 0

  @doc """
  The oldest open transaction that has written something, if the domain outbox
  can tell. Delivery waits for it; a projection wait logs it on timeout.
  """
  @spec oldest_write_transaction() :: map() | nil
  def oldest_write_transaction do
    {outbox, outbox_opts} = config!(:domain).outbox

    if function_exported?(outbox, :oldest_write_transaction, 1),
      do: outbox.oldest_write_transaction(outbox_opts),
      else: nil
  rescue
    _ -> nil
  end

  @doc false
  def ports(log) do
    config = config!(log)
    Map.take(config, [:outbox, :inbox, :dead_letters])
  end

  @doc false
  def matches?(%Subscription{log: :domain}, _message), do: true

  def matches?(%Subscription{log: :integration, key: pattern}, %{routing_key: routing_key})
      when is_binary(routing_key),
      do: Pattern.match?(pattern, routing_key)

  def matches?(_subscription, _message), do: false
end
