defmodule Dobro.Runtime.AggregateActorExecuteTest do
  # How an actor answers each command by the command's own `load`: the
  # aggregate it loaded (or none) is its state, whichever command started it.
  use ExUnit.Case, async: false

  alias Dobro.App.Auth.TenantContext
  alias Dobro.Infra.Data.WriteRepo.UnitOfWork
  alias Dobro.Runtime.ActorLock.Memory
  alias Dobro.Runtime.AggregateActor
  alias Dobro.Runtime.AggregateSupervisor

  @saved %{id: 1}

  defmodule StubWriteRepo do
    @moduledoc false

    # Identity 1 is saved; any other is missing.
    def get_by(%{id: 1}, _context),
      do: {:ok, UnitOfWork.new(%{aggregate: %{name: "saved"}, schema: nil})}

    def get_by(_identity, _context), do: {:ok, nil}
  end

  defmodule SampleAggregate do
    @moduledoc false

    # Each refuses, saying how it was called, so nothing is committed.

    # `load :optional`: creates when missing, updates when saved.
    def save(contract), do: {:error, {:created, contract}}
    def save(aggregate, _contract), do: {:error, {:updated, aggregate}}

    # `load :required`: only ever on a saved aggregate.
    def arrange(aggregate, _contract), do: {:error, {:arranged, aggregate}}

    # `load :optional`, create-only (no `/2`): a create whose identity is
    # generated, or supplied by the client.
    def create(contract), do: {:error, {:created, contract}}
  end

  setup do
    previous_lock = Application.get_env(:dobro_runtime, :actor_lock)
    previous_registry = Application.get_env(:dobro_spec, :adapter_registry)
    previous_write = Application.get_env(:dobro_spec, Dobro.Infra.Data.WriteRepo.Port)

    Application.put_env(:dobro_runtime, :actor_lock, {Memory, []})
    Application.put_env(:dobro_spec, :adapter_registry, Dobro.Runtime.TestAdapterRegistry)
    Application.put_env(:dobro_spec, Dobro.Infra.Data.WriteRepo.Port, StubWriteRepo)

    start_supervised!({Registry, keys: :unique, name: Dobro.Runtime.Registry})
    start_supervised!(Memory)
    start_supervised!({AggregateSupervisor, []})

    on_exit(fn ->
      restore(:dobro_runtime, :actor_lock, previous_lock)
      restore(:dobro_spec, :adapter_registry, previous_registry)
      restore(:dobro_spec, Dobro.Infra.Data.WriteRepo.Port, previous_write)
    end)

    :ok
  end

  defp actor(identity) do
    tenant = TenantContext.new(id: 1, identifier: "acme")
    {:ok, pid} = AggregateSupervisor.ensure_started(SampleAggregate, tenant, identity)
    pid
  end

  defp run(pid, fun, load), do: AggregateActor.execute(pid, fun, %{}, load, nil, nil)

  test "a command that needs a missing aggregate does not stop the next from creating it" do
    pid = actor(%{id: 2})

    assert {:error, %Dobro.Error{reason: :not_found}} = run(pid, :arrange, :required)
    # Straight after, on the same actor: the create runs.
    assert {:error, {:created, %{}}} = run(pid, :save, :optional)
  end

  test "a refused create leaves a command that needs the aggregate not found" do
    pid = actor(%{id: 3})

    assert {:error, {:created, %{}}} = run(pid, :save, :optional)
    # Not `arrange/1`, which does not exist: the actor answers, and lives.
    assert {:error, %Dobro.Error{reason: :not_found}} = run(pid, :arrange, :required)
    assert Process.alive?(pid)
  end

  test "an actor stopped before the call reaches it says so: the command did not run" do
    pid = actor(%{id: 5})
    DynamicSupervisor.terminate_child(AggregateSupervisor, pid)

    assert {:error, :actor_stopped} = run(pid, :save, :optional)
  end

  test "a saved aggregate is given to every command" do
    pid = actor(@saved)

    assert {:error, {:updated, %{name: "saved"}}} = run(pid, :save, :optional)
    assert {:error, {:arranged, %{name: "saved"}}} = run(pid, :arrange, :required)
  end

  test "a create-only command creates on an identity with no aggregate" do
    pid = actor(%{id: 4})

    assert {:error, {:created, %{}}} = run(pid, :create, :optional)
  end

  test "a create-only command on an identity that has an aggregate is already_exists" do
    pid = actor(@saved)

    assert {:error, %Dobro.Error{reason: :already_exists}} = run(pid, :create, :optional)
    # The actor answers, and lives, for the next command.
    assert {:error, {:updated, %{name: "saved"}}} = run(pid, :save, :optional)
    assert Process.alive?(pid)
  end

  defp restore(app, key, nil), do: Application.delete_env(app, key)
  defp restore(app, key, value), do: Application.put_env(app, key, value)
end
