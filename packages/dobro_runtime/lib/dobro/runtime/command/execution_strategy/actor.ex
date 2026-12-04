defmodule Dobro.Runtime.Command.ExecutionStrategy.Actor do
  @moduledoc """
  Routes all commands through an aggregate actor GenServer.

  Commands must carry an identity. Use `:actor_when_identified` when some
  commands are creates without identity.
  """

  @behaviour Dobro.App.Command.ExecutionStrategy

  alias Dobro.App.CommandHandler.Pipeline, as: CommandPipeline
  alias Dobro.App.Command.Commit
  alias Dobro.App.Command.Strategy
  alias Dobro.Error
  alias Dobro.Pipeline
  alias Dobro.Runtime.{AggregateActor, AggregateSupervisor}

  import Dobro.Pipeline

  # An actor found as it stops is gone by the call, which never reaches it:
  # the command runs again in the actor started in its place.
  @stopped_attempts 3
  @stopped_backoff_ms 10

  @impl true
  def execute(%Pipeline{} = pipeline, call_fn, aggregate_module, _opts, %Strategy{} = strategies) do
    if pipeline.state.identity do
      invoke_actor(pipeline, call_fn, aggregate_module, strategies)
    else
      merge_errors(
        pipeline,
        Error.new(:execution_strategy_requires_identity,
          description: "execution_strategy: :actor requires a command identity"
        )
      )
    end
  end

  defp invoke_actor(
         %Pipeline{} = pipeline,
         call_fn,
         aggregate_module,
         strategies,
         attempts \\ @stopped_attempts
       ) do
    contract = CommandPipeline.contract_from_pipeline(pipeline)

    case AggregateSupervisor.ensure_started(
           aggregate_module,
           pipeline.config.tenant,
           pipeline.state.identity,
           persistence_strategy: persistence_shorthand(strategies)
         ) do
      {:ok, pid} ->
        case AggregateActor.execute(
               pid,
               call_fn,
               contract,
               load_mode(pipeline),
               pipeline.input.message_identity,
               strategies,
               Commit.commit_opts(pipeline)
             ) do
          {:ok, result} ->
            put_in(pipeline.state, %{
              pipeline.state
              | unit_of_work: %{pipeline.state.unit_of_work | aggregate: result.value},
                events: result.events ++ pipeline.state.events
            })

          {:error, :actor_stopped} when attempts > 1 ->
            Process.sleep(@stopped_backoff_ms)
            invoke_actor(pipeline, call_fn, aggregate_module, strategies, attempts - 1)

          {:error, :actor_stopped} ->
            merge_errors(pipeline, Error.new(:aggregate_unavailable))

          {:error, error} ->
            merge_errors(pipeline, error)
        end

      {:error, error} ->
        merge_errors(pipeline, error)
    end
  end

  # The command declares it (`load :optional`); handlers do not override it.
  # Sent with each command: the actor answers or creates per command.
  defp load_mode(%Pipeline{input: %command_module{}}) do
    if function_exported?(command_module, :__load_mode__, 0),
      do: command_module.__load_mode__(),
      else: :required
  end

  defp persistence_shorthand(%Strategy{
         persistence: {Dobro.App.Command.PersistenceStrategy.Stateful, _}
       }),
       do: :stateful

  defp persistence_shorthand(%Strategy{
         persistence: {Dobro.App.Command.PersistenceStrategy.EventSourced, _}
       }),
       do: :event_sourced

  defp persistence_shorthand(%Strategy{persistence: {mod, _}}), do: mod
end
