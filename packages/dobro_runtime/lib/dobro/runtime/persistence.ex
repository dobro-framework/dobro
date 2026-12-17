defmodule Dobro.Runtime.Persistence do
  @moduledoc """
  Loads an aggregate for its actor, the way the aggregate declares
  (`use Dobro.Domain.Aggregate, persistence_strategy: …`): an event-sourced
  aggregate is replayed from its stream, any other is read from its write
  repo. A missing aggregate loads as none (`aggregate: nil`); whether a
  command may run without one is decided per command, in the actor.
  """

  alias Dobro.App.Command.PersistenceStrategy.EventSourced
  alias Dobro.App.Command.Strategy
  alias Dobro.App.EventStore
  alias Dobro.Error
  alias Dobro.Infra.Data.RepoContext
  alias Dobro.Infra.Data.WriteRepo.UnitOfWork

  use Dobro.Spec.Consumer, ports: [write_repo: Dobro.Infra.Data.WriteRepo.Port]

  @spec load(module(), atom(), map() | nil, term()) :: {:ok, UnitOfWork.t()} | {:error, term()}
  def load(aggregate_module, load_fn, identity, tenant) do
    case Strategy.resolve(nil, [], aggregate_module).persistence do
      {EventSourced, _opts} -> load_from_event_store(aggregate_module, identity, tenant)
      _ -> load_from_write_repo(aggregate_module, load_fn, identity, tenant)
    end
  end

  defp load_from_event_store(_aggregate_module, nil, _tenant), do: {:ok, none()}

  defp load_from_event_store(aggregate_module, identity, tenant) do
    stream_name = EventStore.stream_id(aggregate_module, tenant, identity)

    case EventStore.replay(aggregate_module, stream_name) do
      {:ok, nil} -> {:ok, none()}
      {:ok, aggregate} -> {:ok, UnitOfWork.new(%{aggregate: aggregate, schema: nil})}
      {:error, error} -> {:error, error}
    end
  end

  defp load_from_write_repo(aggregate_module, load_fn, identity, tenant) do
    repo_module = write_repo(for: [aggregate: aggregate_module, operation: load_fn])
    context = RepoContext.for_tenant(tenant, :write)

    load_fn_result =
      if is_nil(identity) do
        repo_module |> apply(load_fn, [context])
      else
        repo_module |> apply(load_fn, [identity, context])
      end

    case load_fn_result do
      {:ok, nil} -> {:ok, none()}
      {:ok, unit_of_work} -> {:ok, unit_of_work}
      {:error, %Error{reason: :not_found}} -> {:ok, none()}
      {:error, error} -> {:error, repo_error_to_error_struct(error)}
      error -> {:error, repo_error_to_error_struct(error)}
    end
  end

  defp none, do: UnitOfWork.new(%{aggregate: nil, schema: nil})

  defp repo_error_to_error_struct(%Error{} = error), do: error

  # A write repo's changeset errors, kept as they are: a unique constraint
  # among them is how a create that lost a race on a natural key is retried.
  defp repo_error_to_error_struct([%Error{} | _] = errors), do: errors

  defp repo_error_to_error_struct(error) when is_atom(error),
    do: Error.new(error)

  defp repo_error_to_error_struct(error),
    do: Error.new(:repo_error, description: inspect(error))
end
