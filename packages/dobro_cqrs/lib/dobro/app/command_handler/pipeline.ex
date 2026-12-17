defmodule Dobro.App.CommandHandler.Pipeline do
  @moduledoc """
  Command-handler pipeline steps: identity resolution, specification checks,
  domain invocation, and persistence used during command execution.
  """

  alias Dobro.App.Command.Middleware, as: CommandMiddleware
  alias Dobro.App.Command.Strategy
  alias Dobro.App.CommandHandler.State
  alias Dobro.App.ExecutionContext
  alias Dobro.App.ResultCaster
  alias Dobro.Domain.SpecificationContext
  alias Dobro.Error
  alias Dobro.Pipeline
  alias Dobro.Tenant

  import Dobro.Pipeline, except: [finalize: 1, finalize: 2]

  @doc "Initialises a command-handler pipeline from a command struct."
  def pipeline(%_{} = command) do
    pipeline(command, [])
  end

  @doc "Initialises a command-handler pipeline from a command and context or options."
  def pipeline(%_{} = command, context_or_opts) do
    case context_or_opts do
      %ExecutionContext{} = execution_context ->
        pipeline(command, execution_context, [])

      opts when is_list(opts) ->
        state = %State{}

        Pipeline.new(
          state: state,
          input: command,
          config: pipeline_config(nil, opts)
        )
        |> setup_context()
        |> transform_payload(Keyword.get(opts, :transform_payload))
        |> init_contract_attrs()
        |> run_middleware(:before_contract)
        |> build_contract(Keyword.get(opts, :contract))
        |> run_middleware(:after_contract)
    end
  end

  def pipeline(%_{} = command, %ExecutionContext{} = execution_context, opts)
      when is_list(opts) do
    state = %State{}

    Pipeline.new(
      state: state,
      input: command,
      config: pipeline_config(execution_context, opts)
    )
    |> setup_context()
    |> transform_payload(Keyword.get(opts, :transform_payload))
    |> init_contract_attrs()
    |> run_middleware(:before_contract)
    |> build_contract(Keyword.get(opts, :contract))
    |> run_middleware(:after_contract)
  end

  defp pipeline_config(nil, opts) do
    %{
      tenant: nil,
      opts: opts,
      middleware: Keyword.get(opts, :middleware, [])
    }
  end

  defp pipeline_config(execution_context, opts) do
    %{
      execution_context: execution_context,
      tenant: nil,
      opts: opts,
      middleware: Keyword.get(opts, :middleware, [])
    }
  end

  def run(pipeline, function) do
    bind(pipeline, fn pipeline ->
      function.(pipeline.state.contract)
      |> case do
        {:ok, result} -> put_result(pipeline, result)
        {:error, error} -> add_error(pipeline, error)
      end
    end)
  end

  def setup_context(pipeline) do
    execution_context =
      Map.get(pipeline.config, :execution_context, %ExecutionContext{})

    case Tenant.normalize(execution_context.tenant) do
      {:ok, tenant} ->
        pipeline
        |> put_in([Access.key(:config), Access.key(:tenant)], tenant)
        |> then(fn pipeline ->
          case Map.get(pipeline.config, :execution_context) do
            %ExecutionContext{} = ctx ->
              put_in(pipeline, [Access.key(:config), Access.key(:execution_context)], %{
                ctx
                | tenant: tenant
              })

            _ ->
              pipeline
          end
        end)

      {:error, %Error{} = error} ->
        merge_errors(pipeline, error)

      {:error, reason} ->
        merge_errors(pipeline, Error.new(reason))
    end
  end

  def put_result(pipeline, result) do
    put_in(pipeline.state.result, result)
  end

  def put_in_workspace(pipeline, key, value) do
    put_in(pipeline.state.workspace[key], value)
  end

  def get_from_workspace(pipeline, key) do
    pipeline.state.workspace[key]
  end

  def identify(pipeline, opts \\ [])

  def identify(%Pipeline{input: _input} = pipeline, opts) do
    identify_mode = Keyword.get(opts, :identify, :get_by)
    custom_identify_fn_provided = Keyword.has_key?(opts, :identify)
    identity = pipeline.input.identity

    identity_fn =
      if is_nil(identity) do
        nil
      else
        Keyword.get(opts, :identity_fn) ||
          fn id, _ctx -> default_identity_fn(id, identify_mode) end
      end

    bind(pipeline, fn pipeline ->
      execution_context =
        Map.get(pipeline.config, :execution_context) || %ExecutionContext{}

      resolved_identity =
        if identity_fn, do: identity_fn.(identity, execution_context), else: {:ok, nil}

      if is_nil(identity) and not custom_identify_fn_provided do
        pipeline
      else
        pipeline
        |> apply_resolved_identity(resolved_identity)
        |> fall_back_to_create_identity(resolved_identity)
      end
    end)
  end

  # The natural key found no aggregate (`identity_fn` gave `{:ok, nil}`): a
  # command that declares `create_identity` creates under it, so its actor is
  # keyed by the new id from the start. Without one, nil keeps its meaning (the
  # command runs inline, as `SetSettings` relies on).
  defp fall_back_to_create_identity(%Pipeline{} = pipeline, {:ok, nil}) do
    case Map.get(pipeline.input, :create_identity) do
      nil ->
        pipeline

      create_identity ->
        pipeline
        |> put_in([Access.key(:state), Access.key(:identity)], identity_map(create_identity))
        |> put_in_workspace(:identity_from_create_identity, true)
    end
  end

  defp fall_back_to_create_identity(pipeline, _resolved), do: pipeline

  defp identity_map(%_{} = identity), do: Map.from_struct(identity)
  defp identity_map(%{} = identity), do: identity

  def put_aggregate_result(%Pipeline{state: %{unit_of_work: %{aggregate: aggregate}}} = pipeline) do
    bind(pipeline, fn pipeline ->
      put_in(pipeline.state.result, aggregate)
    end)
  end

  def specify(%Pipeline{} = pipeline, specifications) do
    bind(pipeline, fn pipeline ->
      context = specification_context(pipeline)

      case check_specifications(specifications, context) do
        :ok -> pipeline
        {:error, error} -> merge_errors(pipeline, error)
      end
    end)
  end

  @doc """
  Adds a response signal to the command's result (e.g. `SignedIn`, which the
  web layer turns into a cookie). Signals are not domain events: they are not
  versioned, stored or published. Domain state changes go through the
  aggregate (`add_event`, `defapply`).
  """
  def emit(%Pipeline{} = pipeline, event_function, _opts \\ []) do
    bind(pipeline, fn pipeline ->
      put_in(pipeline.state, %{
        pipeline.state
        | events: [event_function.(pipeline) | pipeline.state.events]
      })
    end)
  end

  @doc """
  Standard command path: specify → identify → before_execute → execute_aggregate →
  after_execute → put_command_result → finalize.

  Prefer the short-form `execute_command/2` macro from `use Dobro.App.CommandHandler`
  in handlers; call this arity when you need an explicit aggregate or handler module.
  """
  def execute_command(%Pipeline{} = pipeline, call_fn, aggregate_module, handler_module) do
    executed = run_command(pipeline, call_fn, aggregate_module, handler_module)

    # Lost a race to create on a natural key: retried once from the start, so
    # `identify/2` now finds the winner and the command updates it.
    executed =
      if lost_create_race?(executed),
        do: run_command(pipeline, call_fn, aggregate_module, handler_module),
        else: executed

    finalize(executed, [:result, :version, :events])
  end

  defp run_command(pipeline, call_fn, aggregate_module, handler_module) do
    specifications = Keyword.get(pipeline.config.opts, :if, [])

    pipeline
    |> specify(specifications)
    |> identify(pipeline.config.opts)
    |> run_middleware(:before_execute)
    |> execute_aggregate(call_fn, aggregate_module, pipeline.config.opts, handler_module)
    |> run_middleware(:after_execute)
    |> put_command_result()
  end

  # A create keyed by its `create_identity` (the natural key found nothing)
  # that a unique constraint refused: another create of the same natural key
  # committed first.
  defp lost_create_race?(%Pipeline{errors: [_ | _] = errors} = pipeline) do
    get_from_workspace(pipeline, :identity_from_create_identity) == true and
      Enum.any?(errors, &match?(%Error{context: %{constraint: :unique}}, &1))
  end

  defp lost_create_race?(_pipeline), do: false

  @doc "Runs command middleware registered for `phase`."
  def run_middleware(%Pipeline{} = pipeline, phase) when is_atom(phase) do
    CommandMiddleware.run(pipeline, phase)
  end

  @doc """
  Sets `:result` from the aggregate, copies `:version`, and applies `:transform_result` from opts.
  """
  def put_command_result(%Pipeline{} = pipeline) do
    transform_result_fn = Keyword.get(pipeline.config.opts, :transform_result)

    pipeline
    |> put_aggregate_result()
    |> put_result_version()
    |> transform_result(transform_result_fn)
  end

  @doc """
  Finalizes a command pipeline and casts `:result` to the command's `result` type.
  """
  def finalize(%Pipeline{input: %mod{}} = pipeline, :result) do
    case Pipeline.finalize(pipeline, :result) do
      {:ok, result} -> ResultCaster.cast_message_result(mod, result)
      other -> other
    end
  end

  def finalize(%Pipeline{input: %mod{}} = pipeline, keys) when is_list(keys) do
    case Pipeline.finalize(pipeline, keys) do
      {:ok, wrapped} -> cast_wrapped_result(wrapped, keys, mod)
      other -> other
    end
  end

  def finalize(%Pipeline{} = pipeline), do: Pipeline.finalize(pipeline)

  defp cast_wrapped_result(wrapped, keys, mod) do
    if :result in keys do
      case ResultCaster.cast_message_result(mod, wrapped.result) do
        {:ok, casted} -> {:ok, %{wrapped | result: casted}}
        error -> error
      end
    else
      {:ok, wrapped}
    end
  end

  def specification_context(%Pipeline{
        state: %{contract: contract},
        input: input,
        config: config
      }) do
    SpecificationContext.new(
      contract,
      Map.get(input, :identity),
      Map.get(config, :tenant),
      auth_context(Map.get(config, :execution_context))
    )
  end

  defp auth_context(%{auth_context: auth}), do: auth
  defp auth_context(_), do: nil

  def put_result_version(%Pipeline{state: %{result: result}} = pipeline) do
    if is_map(result) and Map.has_key?(result, :version) do
      put_in(pipeline.state.version, Map.get(result, :version))
    else
      pipeline
    end
  end

  @doc """
  Resolves execution/persistence/delivery strategies and runs the aggregate function.

  Prefer the short-form `execute_aggregate/2-3` macros from `use Dobro.App.CommandHandler`
  in handlers; call this arity for explicit aggregate, opts, or handler module.
  """
  def execute_aggregate(pipeline, call_fn, aggregate_module, opts \\ [], handler_module \\ nil) do
    bind(pipeline, fn pipeline ->
      strategies = Strategy.resolve(handler_module, opts, aggregate_module)
      {execution_mod, execution_opts} = strategies.execution

      execution_mod.execute(
        pipeline,
        call_fn,
        aggregate_module,
        Keyword.merge(opts, execution_opts),
        strategies
      )
    end)
  end

  def call_aggregate(pipeline, aggregate_module, aggregate_fn) do
    if pipeline.state.unit_of_work.aggregate do
      apply(aggregate_module, aggregate_fn, [
        pipeline.state.unit_of_work.aggregate,
        contract_from_pipeline(pipeline)
      ])
    else
      apply(aggregate_module, aggregate_fn, [contract_from_pipeline(pipeline)])
    end
  end

  def contract_from_pipeline(pipeline) do
    pipeline.state.contract
  end

  def invoke_direct(pipeline, call_fn, aggregate_module, _opts \\ []) do
    case call_aggregate(pipeline, aggregate_module, call_fn) do
      {:ok, result} ->
        put_in(pipeline.state, %{
          pipeline.state
          | unit_of_work: %{pipeline.state.unit_of_work | aggregate: result.value},
            events: result.events ++ pipeline.state.events
        })

      {:error, error} ->
        pipeline |> merge_errors(error)
    end
  end

  def transform_payload(pipeline, transform_fn) when is_function(transform_fn) do
    bind(pipeline, fn pipeline ->
      put_in(pipeline.input.payload, transform_fn.(pipeline.input.payload))
    end)
  end

  def transform_payload(pipeline, _), do: pipeline

  @doc """
  Initialises `state.contract_attrs` from the (possibly transformed) payload as a plain map.
  """
  def init_contract_attrs(pipeline) do
    bind(pipeline, fn pipeline ->
      put_in(pipeline.state.contract_attrs, payload_to_attrs(pipeline.input.payload))
    end)
  end

  def transform_result(pipeline, transform_fn) when is_function(transform_fn) do
    bind(pipeline, fn pipeline ->
      put_in(pipeline.state.result, transform_fn.(pipeline.state.result))
    end)
  end

  def transform_result(pipeline, _), do: pipeline

  def put_contract(pipeline, contract) do
    put_in(pipeline.state.contract, contract)
  end

  @doc """
  Builds the domain contract onto the pipeline from `state.contract_attrs`.

  `contract` may be:

  - `nil` — use the command payload as-is
  - a module — `Module.new(contract_attrs)`
  - an arity-2 function — `fun.(contract_attrs, execution_context)` returning
    `{:ok, contract} | {:error, term}`
  """
  def build_contract(pipeline, contract \\ nil)

  def build_contract(pipeline, nil) do
    put_contract(pipeline, pipeline.input.payload)
  end

  def build_contract(pipeline, contract_module) when is_atom(contract_module) do
    bind(pipeline, &put_built_contract(&1, contract_module))
  end

  def build_contract(pipeline, contract_fn) when is_function(contract_fn, 2) do
    bind(pipeline, &put_built_contract_fn(&1, contract_fn))
  end

  defp put_built_contract(pipeline, contract_module) do
    case contract_module.new(pipeline.state.contract_attrs) do
      {:ok, built_contract} ->
        put_contract(pipeline, built_contract)

      {:error, error} ->
        merge_errors(pipeline, error)
    end
  end

  defp put_built_contract_fn(pipeline, contract_fn) do
    execution_context =
      Map.get(pipeline.config, :execution_context) || %ExecutionContext{}

    case contract_fn.(pipeline.state.contract_attrs, execution_context) do
      {:ok, built_contract} ->
        put_contract(pipeline, built_contract)

      {:error, error} ->
        merge_errors(pipeline, error)
    end
  end

  defp payload_to_attrs(%_{} = payload), do: Map.from_struct(payload)
  defp payload_to_attrs(%{} = payload), do: payload
  defp payload_to_attrs(payload), do: %{value: payload}

  defp apply_resolved_identity(pipeline, {:ok, identity}) do
    put_in(pipeline.state.identity, identity)
  end

  defp apply_resolved_identity(pipeline, {:error, %Error{} = error}) do
    merge_errors(pipeline, error)
  end

  defp apply_resolved_identity(pipeline, {:error, missing}) do
    merge_errors(
      pipeline,
      Error.new(:missing_identity_fields, description: inspect(missing))
    )
  end

  defp check_specifications(specifications, context) do
    Enum.reduce_while(specifications, :ok, fn specification, acc ->
      if specification.satisfied_by?(context) do
        {:cont, acc}
      else
        {:halt, {:error, specification_error(specification, context)}}
      end
    end)
  end

  defp specification_error(specification, context) do
    Error.new(specification.reason(),
      description: specification_description(specification, context),
      path: specification_path(specification)
    )
  end

  # `description/1` can use the command context (for example a stored reason).
  # `description/0` stays the static fallback.
  defp specification_description(specification, context) when is_atom(specification) do
    if Code.ensure_loaded?(specification) and function_exported?(specification, :description, 1) do
      specification.description(context)
    else
      specification.description()
    end
  end

  defp specification_path(specification) when is_atom(specification) do
    if Code.ensure_loaded?(specification) and function_exported?(specification, :path, 0) do
      specification.path()
    end
  end

  defp default_identity_fn(identity, identify_fn) do
    identity_map = Map.from_struct(identity)
    identity_keys = Map.keys(identity_map)

    if identify_fn == :get and identity_keys == [:id],
      do: {:ok, Map.get(identity_map, hd(identity_keys))},
      else: {:ok, identity_map}
  end
end
