defmodule Dobro.App.Api do
  @moduledoc """
  Public API DSL with policy + middleware pipeline.
  """

  alias Dobro.App.Api.Pipeline
  alias Dobro.App.{ExecutionContext, ResultCaster}

  @default_api_middleware [
    Dobro.App.Api.Middleware.Logger,
    Dobro.App.Api.Middleware.Auth,
    Dobro.App.Api.Middleware.Tenant
  ]

  @doc """
  Default route middleware.

  Resolved at runtime from `Application.get_env(:dobro_cqrs, :api_middleware, …)`
  so hosts can override without touching every route. Falls back to Logger, Auth, and Tenant.
  """
  def default_middleware do
    Application.get_env(:dobro_cqrs, :api_middleware, @default_api_middleware)
  end

  defmacro __using__(opts \\ []) do
    context = Keyword.get(opts, :context)
    port = Keyword.fetch!(opts, :port)
    surfaces = Keyword.get(opts, :surfaces, [])
    api_port = Dobro.App.Api.Port
    module = __CALLER__.module
    Module.register_attribute(module, :api_surfaces, persist: false)
    Module.put_attribute(module, :api_surfaces, surfaces)

    quote do
      use Dobro.Spec.Adapter,
        ports: [unquote(port), unquote(api_port)],
        port_for: [{unquote(api_port), [surfaces: unquote(surfaces)]}]

      use Dobro.Contract

      import Dobro.App.Api
      import Dobro.App.Api.WaitForHelpers
      import Dobro.Schema.TypeHelpers

      Module.register_attribute(__MODULE__, :commands, accumulate: true)
      Module.register_attribute(__MODULE__, :queries, accumulate: true)
      Module.register_attribute(__MODULE__, :subscriptions, accumulate: true)
      Module.put_attribute(__MODULE__, :context, unquote(context))
      Module.put_attribute(__MODULE__, :api_surfaces, unquote(surfaces))

      @before_compile {unquote(__MODULE__), :__before_compile__}
    end
  end

  def __command__(name, command_module, opts, %Macro.Env{module: module}) do
    Module.put_attribute(module, :commands, {name, {command_module, opts}})
  end

  def __query__(name, query_module, opts, %Macro.Env{module: module}) do
    Module.put_attribute(module, :queries, {name, {query_module, opts}})
  end

  def __subscription__(name, opts, %Macro.Env{module: module}) do
    Module.put_attribute(module, :subscriptions, {name, opts})
  end

  def __context__(context, %Macro.Env{module: module}) do
    Module.put_attribute(module, :context, context)
  end

  defmacro context(context) do
    __context__(context, __CALLER__)
  end

  def handle_result(module, type, result, context, returning, args \\ %{})

  def handle_result(module, :command, result, context, returning, args)
      when not is_nil(returning) do
    # Merge original mutation args (e.g. tenant_id) with the command result so
    # tenant-scoped `returning:` queries still receive required identity fields.
    returning_input =
      args
      |> result_to_map()
      |> Map.merge(result_to_map(extract_result(result)))

    # `returning:` answers the command's own request: its context carries the
    # command's result selection, which the returning route takes.
    case apply(module, returning, [returning_input, context]) do
      {:ok, returning_result} ->
        {:ok, %{result | result: returning_result}}

      # The command is saved but its projection is late (`on_timeout: :pending`):
      # answer with no result rather than fail a write that happened.
      {:error, error} ->
        if Dobro.App.Api.WaitForHelpers.projection_pending?(result),
          do: {:ok, %{result | result: nil}},
          else: {:error, error}
    end
  end

  def handle_result(_module, :command, result, _context, _returning, _args) do
    {:ok, result}
  end

  def handle_result(_, :query, result, _, _, _) do
    {:ok, result}
  end

  @doc false
  # A query's `enrich` declarations name the records its handler's result
  # refers to, as far as the request selects them (`Dobro.App.Query.enrich/2`).
  def enrich(:query, %mod{}, result, context) do
    if function_exported?(mod, :__enriches__, 0),
      do: Dobro.App.Enrich.run(result, mod.__enriches__(), context),
      else: result
  end

  def enrich(_type, _message, result, _context), do: result

  @doc false
  def take_selection(%ExecutionContext{selection: selection} = context),
    do: {selection, %{context | selection: nil}}

  def take_selection(context), do: {nil, context}

  @doc false
  def give_selection(%ExecutionContext{} = context, selection),
    do: %{context | selection: selection}

  def give_selection(context, _selection), do: context

  def cast_route_result(:query, result, _returning, result_mod) do
    ResultCaster.cast(result, result_mod)
  end

  def cast_route_result(:command, result, returning, _result_mod) when not is_nil(returning) do
    {:ok, result}
  end

  def cast_route_result(:command, %{result: _} = result, _returning, result_mod) do
    case ResultCaster.cast(result.result, result_mod) do
      {:ok, casted} -> {:ok, %{result | result: casted}}
      {:error, error} -> {:error, error}
    end
  end

  def cast_route_result(:command, result, _returning, _result_mod) do
    {:ok, result}
  end

  defp extract_result(%{result: result}) do
    result
  end

  defp result_to_map(%_{} = struct) do
    struct
    |> Map.from_struct()
    |> Map.delete(:__meta__)
  end

  defp result_to_map(%{} = map), do: map
  defp result_to_map(_other), do: %{}

  @doc """
  Declares a subscription on this API.

  `args` and `result` are contracts, or `result` is a query module whose result
  type is reused. `topic` is `{module, function}`. The function receives the
  argument map and returns the topic string. Publishers call that same function.
  GraphQL projects the declaration. This does not add a route function.
  """
  defmacro subscription(name, opts) do
    env = __CALLER__
    # Evaluated with the module body, so `policy: @read` sees the attribute.
    policy_opts = Keyword.take(opts, [:policy, :policies])
    args_mod = Macro.expand(Keyword.fetch!(opts, :args), env)
    result_mod = Macro.expand(Keyword.fetch!(opts, :result), env)
    {topic_mod, topic_fun} = expand_topic!(Keyword.fetch!(opts, :topic), env)
    surfaces = surfaces_for(opts, name)

    quote do
      unquote(__MODULE__).__subscription__(
        unquote(name),
        [
          args: unquote(args_mod),
          result: unquote(result_mod),
          topic: {unquote(topic_mod), unquote(topic_fun)},
          surfaces: unquote(surfaces),
          policy: Dobro.App.Api.Policy.normalize!(unquote(policy_opts), unquote(name))
        ],
        __ENV__
      )
    end
  end

  @doc """
  Authorizes a subscription like a route (Logger, Auth, Tenant with its
  `policy:`), and returns its topic prefixed with the subscriber's tenant, so a
  subscriber only receives its own tenant's messages.
  """
  @spec authorize_subscription(module(), atom(), map(), ExecutionContext.t() | map()) ::
          {:ok, String.t()} | {:error, term()}
  def authorize_subscription(api, name, args, context) do
    context = ExecutionContext.new(context)
    opts = api.__subscriptions__(name)
    {topic_mod, topic_fun} = Keyword.fetch!(opts, :topic)

    Pipeline.execute(
      Pipeline.PipelineContext.new(%{
        name: {api, name},
        type: :subscription,
        policy: Keyword.fetch!(opts, :policy),
        resource: Dobro.App.Api.Policy.namespace(api.__context__()),
        middleware: default_middleware(),
        surfaces: Keyword.get(opts, :surfaces, []),
        args: args,
        run: fn ->
          {:ok,
           topic_prefix(context.tenant) <> ":" <> topic_for(topic_mod, topic_fun, args, context)}
        end
      }),
      context
    )
  end

  @doc false
  # A command run on behalf of a message (`ExecutionContext.caused_by/2`)
  # takes the message's correlation and names it as its causation; a query,
  # or a context with no cause, is left as it is.
  def caused_by(
        %{message_identity: %Dobro.Domain.Messages.MessageIdentity{} = identity} = command,
        %ExecutionContext{causation: %Dobro.Domain.Messages.MessageIdentity{} = cause}
      ) do
    %{
      command
      | message_identity: Dobro.Domain.Messages.MessageIdentity.corresponding_to(identity, cause)
    }
  end

  def caused_by(query_or_cmd, _context), do: query_or_cmd

  @doc """
  The topics to publish a subscription's message on: the owning tenant's, and
  the global one admins (working without a tenant) subscribe to.

  A topic function of arity 2 also gets an execution context (the
  subscriber's when subscribing; `context` here when publishing), e.g. to make
  a topic per user.
  """
  @spec publish_topics(module(), atom(), map(), term(), ExecutionContext.t() | nil) ::
          [String.t()]
  def publish_topics(api, name, args, tenant_id, context \\ nil) do
    {topic_mod, topic_fun} = Keyword.fetch!(api.__subscriptions__(name), :topic)
    base = topic_for(topic_mod, topic_fun, args, context)
    global = "global:" <> base

    if is_nil(tenant_id),
      do: [global],
      else: [topic_prefix(Dobro.App.Auth.TenantContext.new(id: tenant_id)) <> ":" <> base, global]
  end

  defp topic_for(topic_mod, topic_fun, args, context) do
    Code.ensure_loaded(topic_mod)

    if function_exported?(topic_mod, topic_fun, 2),
      do: apply(topic_mod, topic_fun, [args, context]),
      else: apply(topic_mod, topic_fun, [args])
  end

  # The tenant's partition key, so a topic is partitioned as its streams are.
  defp topic_prefix(%Dobro.App.Auth.TenantContext{id: id} = tenant) when not is_nil(id),
    do: Dobro.App.Auth.TenantContext.partition_key(tenant)

  defp topic_prefix(%Dobro.App.Auth.GlobalContext{}), do: "global"

  defp topic_prefix(tenant),
    do:
      raise(
        ArgumentError,
        "a subscription needs a tenant or global context, got: #{inspect(tenant)}"
      )

  defp expand_topic!({module_ast, fun}, caller) when is_atom(fun) do
    case Macro.expand(module_ast, caller) do
      module when is_atom(module) ->
        {module, fun}

      other ->
        raise ArgumentError,
              "subscription topic module must be an atom, got: #{inspect(other)}"
    end
  end

  defp expand_topic!(other, _caller) do
    raise ArgumentError,
          "subscription topic must be {module, function}, got: #{inspect(other)}"
  end

  @doc """
  Declares a route: a function `name(args, context)` that runs a query or
  command through the API middleware.

  The route is on its own `surfaces:` when it lists them, and otherwise on the
  API's. `surfaces: []` puts it on none: another context calls it in-process
  (for example from a specification), and no GraphQL schema or AI catalog
  lists it.
  """
  defmacro route(name, opts \\ []) do
    env = __CALLER__

    # Evaluated with the module body, so `policy: @read` sees the attribute.
    policy_opts = Keyword.take(opts, [:policy, :policies])
    handler_mod = Keyword.fetch!(opts, :to)
    command_mod = Keyword.get(opts, :command)
    returning = Keyword.get(opts, :returning)
    wait_for = Keyword.get(opts, :wait_for)
    query_mod = Keyword.get(opts, :query)

    if Keyword.has_key?(opts, :middleware) do
      raise ArgumentError,
            "route #{name}: `middleware:` is not supported on routes, as it would " <>
              "replace Auth and Tenant. Configure :dobro_cqrs, :api_middleware, or " <>
              "use command-handler middleware."
    end

    description = Keyword.get(opts, :description)
    surfaces_expr = surfaces_for(opts, name)
    explicit_result = expand_result(Keyword.get(opts, :result), __CALLER__)

    {type, query_or_cmd_mod} =
      case {command_mod, query_mod} do
        {nil, nil} -> raise "Must provide either a query or a command"
        {nil, query} -> {:query, query}
        {command, nil} -> {:command, command}
      end

    expanded_message = Macro.expand(query_or_cmd_mod, env)
    result_mod = explicit_result || message_result(expanded_message)
    result_ast = Macro.escape(result_mod)

    route_opts =
      [
        returning: returning,
        result: result_ast,
        description: description,
        surfaces: quote(do: @dobro_route_surfaces)
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    run =
      quote do
        args = var!(args)
        # The selection on the context is this route's: it moves onto the
        # query, so the handler's context (which it may pass to other routes)
        # carries none. A command keeps it only for its `returning:` query.
        {selection, context} = Dobro.App.Api.take_selection(var!(context))

        with {:ok, query_or_cmd} <- unquote(query_or_cmd_mod).new(args),
             query_or_cmd = Dobro.App.Query.put_selection(query_or_cmd, selection),
             query_or_cmd = Dobro.App.Api.caused_by(query_or_cmd, context),
             {:ok, query_or_cmd_result} <-
               execute_waiting(unquote(wait_for), query_or_cmd, fn ->
                 unquote(handler_mod).execute(query_or_cmd, context)
               end),
             query_or_cmd_result =
               Dobro.App.Api.enrich(
                 unquote(type),
                 query_or_cmd,
                 query_or_cmd_result,
                 Dobro.App.Api.give_selection(context, selection)
               ),
             {:ok, result} <-
               handle_result(
                 __MODULE__,
                 unquote(type),
                 query_or_cmd_result,
                 Dobro.App.Api.give_selection(context, selection),
                 unquote(returning),
                 args
               ),
             {:ok, casted} <-
               cast_route_result(unquote(type), result, unquote(returning), unquote(result_ast)) do
          {:ok, casted}
        else
          {:error, pipeline} -> {:error, pipeline}
        end
      end

    quote location: :keep do
      # Redefined per route; each route function captures its own value.
      @dobro_route_policy Dobro.App.Api.Policy.normalize!(
                            unquote(policy_opts),
                            unquote(name)
                          )
      @dobro_route_surfaces unquote(surfaces_expr)

      unquote(
        case type do
          :command ->
            quote do
              unquote(__MODULE__).__command__(
                unquote(name),
                unquote(query_or_cmd_mod),
                Keyword.put(unquote(route_opts), :policy, @dobro_route_policy),
                __ENV__
              )
            end

          :query ->
            quote do
              unquote(__MODULE__).__query__(
                unquote(name),
                unquote(query_or_cmd_mod),
                Keyword.put(unquote(route_opts), :policy, @dobro_route_policy),
                __ENV__
              )
            end
        end
      )

      def unquote(name)(args, context) do
        context = ExecutionContext.new(context)

        var!(args) = args
        var!(context) = context

        middleware = Dobro.App.Api.default_middleware()

        Pipeline.execute(
          Pipeline.PipelineContext.new(%{
            name: {unquote(env.module), unquote(name)},
            type: unquote(type),
            policy: @dobro_route_policy,
            resource: Dobro.App.Api.Policy.namespace(@context),
            middleware: middleware,
            surfaces: @dobro_route_surfaces,
            args: args,
            run: fn -> unquote(run) end
          }),
          context
        )
      end
    end
  end

  # A route or subscription that lists `surfaces:` is on exactly those (none
  # for `[]`); one that does not is on its API's. Like `policy:`, the value is
  # evaluated with the module body, so a module attribute works, and it is
  # checked there: anything but atoms raises rather than putting the route on
  # no surface without a word.
  defp surfaces_for(opts, name) do
    case Keyword.fetch(opts, :surfaces) do
      {:ok, surfaces} ->
        quote do
          Dobro.App.Api.surfaces!(unquote(surfaces), __MODULE__, unquote(name))
        end

      :error ->
        quote do: @api_surfaces || []
    end
  end

  @doc false
  # A route's surfaces as a list of atoms, or an error naming the route.
  def surfaces!(surface, module, name) when is_atom(surface) and not is_nil(surface),
    do: surfaces!([surface], module, name)

  def surfaces!(surfaces, module, name) when is_list(surfaces) do
    if Enum.all?(surfaces, &(is_atom(&1) and not is_nil(&1))) do
      surfaces
    else
      raise_surfaces!(surfaces, module, name)
    end
  end

  def surfaces!(other, module, name), do: raise_surfaces!(other, module, name)

  defp raise_surfaces!(value, module, name) do
    raise ArgumentError,
          "#{inspect(module)}.#{name}: surfaces: must be a list of atoms (or a module " <>
            "attribute holding one), got #{inspect(value)}"
  end

  defp expand_result(nil, _env), do: nil

  defp expand_result(result_mod, env) do
    Macro.expand(result_mod, env)
  end

  defp message_result(mod) do
    Code.ensure_compiled(mod)

    if function_exported?(mod, :__result__, 0) do
      mod.__result__()
    end
  end

  def route_result(api_module, :command, name) do
    {_command_mod, opts} = api_module.__commands__(name)
    Keyword.get(opts, :result)
  end

  def route_result(api_module, :query, name) do
    {_query_mod, opts} = api_module.__queries__(name)
    Keyword.get(opts, :result)
  end

  def mutation_result_module(api_module, _command_fn, opts) do
    case Keyword.get(opts, :returning) do
      nil ->
        Keyword.fetch!(opts, :result)

      returning ->
        {_query_mod, query_opts} = api_module.__queries__(returning)
        Keyword.fetch!(query_opts, :result)
    end
  end

  defmacro __before_compile__(env) do
    commands = Module.get_attribute(env.module, :commands) || []
    queries = Module.get_attribute(env.module, :queries) || []
    subscriptions = Module.get_attribute(env.module, :subscriptions) || []

    quote do
      def __commands__, do: unquote(Macro.escape(commands))
      def __commands__(name), do: Keyword.get(__commands__(), name)
      def __queries__, do: unquote(Macro.escape(queries))
      def __queries__(name), do: Keyword.get(__queries__(), name)
      def __subscriptions__, do: unquote(Macro.escape(subscriptions))
      def __subscriptions__(name), do: Keyword.get(__subscriptions__(), name)
      def __context__, do: @context
      def __api_surfaces__, do: @api_surfaces
    end
  end

  defmodule WaitForHelpers do
    @moduledoc """
    Helpers for routes that wait for a projection before they answer.
    """

    require Logger

    @default_timeout 5_000

    @doc """
    Waits for `projection_module` to apply the command's events before the
    route answers, for a response that reads that projection immediately.

    Options:

    - `on_timeout:` — `:pending` (default) answers anyway: the command has
      committed, so the result gets the notice `:projection_pending` and a
      `returning:` read that finds nothing yet gives `nil`. `:error` fails the
      route with `:projection_timeout` instead, for a caller that cannot cope
      with a missing or stale result. Either way the command is saved.
    - `timeout:` — how long to wait, in milliseconds (default `5_000`).
    """
    defmacro wait_for_projection(projection_module, opts \\ []) do
      quote do
        {:wait_for_projection, unquote(projection_module), unquote(opts)}
      end
    end

    @doc """
    Runs a route's handler and, with `wait_for: wait_for_projection(...)`,
    waits until the projection has applied the command's events. The caller is
    subscribed to the projection's acks only for the wait, and leftover acks
    are dropped from its mailbox.
    """
    def execute_waiting(nil, _input, run), do: run.()

    def execute_waiting({:wait_for_projection, projection_module, opts}, input, run) do
      {on_timeout, timeout} = wait_options!(opts)
      pubsub = Dobro.Config.pubsub!()
      topic = projection_module.__ack_stream_name__()

      case Phoenix.PubSub.subscribe(pubsub, topic) do
        :ok ->
          try do
            with {:ok, result} <- run.() do
              case wait(projection_module, input, result, timeout) do
                :ok -> {:ok, result}
                :timeout -> timed_out(on_timeout, projection_module, timeout, result)
              end
            end
          after
            Phoenix.PubSub.unsubscribe(pubsub, topic)
            flush_projection_updates(projection_module.__name__())
          end

        _ ->
          {:error, :could_not_subscribe_to_stream}
      end
    end

    @doc "Whether a route's projection wait timed out (`on_timeout: :pending`)."
    def projection_pending?(%{notices: notices}) when is_list(notices),
      do: :projection_pending in notices

    def projection_pending?(_result), do: false

    defp wait_options!(opts) do
      on_timeout = Keyword.get(opts, :on_timeout, :pending)
      timeout = Keyword.get(opts, :timeout, @default_timeout)

      unless on_timeout in [:pending, :error] do
        raise ArgumentError,
              "wait_for_projection on_timeout: must be :pending or :error, got: #{inspect(on_timeout)}"
      end

      unless is_integer(timeout) and timeout > 0 do
        raise ArgumentError,
              "wait_for_projection timeout: must be milliseconds, got: #{inspect(timeout)}"
      end

      {on_timeout, timeout}
    end

    defp flush_projection_updates(projection_name) do
      receive do
        {:projection_updated, ^projection_name, _causation_id, _version} ->
          flush_projection_updates(projection_name)
      after
        0 -> :ok
      end
    end

    defp wait(projection_module, input, %{events: events} = result, timeout)
         when is_list(events) and events != [] do
      deadline = System.monotonic_time(:millisecond) + timeout
      runtime(:drain, [projection_module])

      await(
        projection_module.__name__(),
        input.message_identity.id,
        result.version,
        deadline
      )
    end

    defp wait(_projection_module, _input, _result, _timeout), do: :ok

    defp await(projection_name, causation_id, result_version, deadline) do
      remaining = max(deadline - System.monotonic_time(:millisecond), 0)

      receive do
        {:projection_updated, ^projection_name, ^causation_id, version}
        when version >= result_version ->
          :ok

        {:projection_updated, ^projection_name, ^causation_id, _version} ->
          await(projection_name, causation_id, result_version, deadline)
      after
        remaining -> :timeout
      end
    end

    defp timed_out(on_timeout, projection_module, timeout, result) do
      blocker = runtime(:oldest_write_transaction, [])

      Logger.warning(
        "#{inspect(projection_module)} did not apply the command within #{timeout}ms; " <>
          "the command is saved. Oldest open write transaction: #{inspect(blocker)}"
      )

      case on_timeout do
        :pending ->
          {:ok, Map.update(result, :notices, [:projection_pending], &[:projection_pending | &1])}

        :error ->
          {:error, :projection_timeout}
      end
    end

    # dobro_cqrs does not depend on dobro_runtime, which delivers the events.
    defp runtime(function, args) do
      events = Module.concat([Dobro.Runtime, Events])

      if Code.ensure_loaded?(events) and function_exported?(events, function, length(args)) do
        apply(events, function, args)
      end
    end
  end
end
