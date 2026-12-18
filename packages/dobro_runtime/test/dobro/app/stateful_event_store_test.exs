defmodule Dobro.Runtime.StatefulEventStoreTest do
  # A stateful aggregate that declares `event_store: true` keeps its history:
  # its row and its events are written together, under the stream an
  # event-sourced load replays.
  use Dobro.Runtime.EventCase, async: false

  alias Dobro.App.Auth.TenantContext
  alias Dobro.App.Command.{Commit, EventEnrichment, Strategy}
  alias Dobro.App.Command.PersistenceStrategy.EventSourced
  alias Dobro.App.EventStore
  alias Dobro.Domain.Messages.MessageIdentity
  alias Dobro.Infra.Data.WriteRepo.UnitOfWork
  alias Dobro.Runtime.Persistence

  defmodule Events do
    use Dobro.Domain.EventDefinition, namespace: "stateful_event_store.events"

    defevent PlanOpened do
      payload do
        field :case_id, :id
        field :name, :string
      end
    end

    defevent PlanRenamed do
      payload do
        field :case_id, :id
        field :name, :string
      end
    end

    defevent PlanLocked do
      payload do
        field :case_id, :id
        field :locked_by, :string
        field :passcode, Dobro.Domain.Secret
      end
    end
  end

  defmodule Plan do
    use Dobro.Domain.Aggregate,
      stream: "stateful_event_store.plan",
      persistence_strategy: :stateful,
      event_store: true

    identity do
      field :case_id, :id
    end

    state do
      field :name, :string
      field :locked_by, :string
      field :passcode, Dobro.Domain.Secret
    end

    defcontract Open do
      field :case_id, :id, required: true
      field :name, :string, required: true
    end

    defcontract Rename do
      field :name, :string, required: true
    end

    defcontract Lock do
      field :locked_by, :string, required: true
      field :passcode, Dobro.Domain.Secret, required: true
    end

    def open(%Open{} = input) do
      pipeline(input)
      |> add_event(Events.PlanOpened)
      |> apply_changes()
    end

    def rename(%__MODULE__{} = plan, %Rename{} = input) do
      plan
      |> pipeline(input)
      |> add_event(Events.PlanRenamed)
      |> apply_changes()
    end

    def lock(%__MODULE__{} = plan, %Lock{} = input) do
      plan
      |> pipeline(input)
      |> add_event(Events.PlanLocked)
      |> apply_changes()
    end

    defapply Events.PlanOpened
    defapply Events.PlanRenamed
    defapply Events.PlanLocked
  end

  # The same plan declared event-sourced: what its actor replays.
  defmodule SourcedPlan do
    use Dobro.Domain.Aggregate,
      stream: "stateful_event_store.sourced_plan",
      persistence_strategy: :event_sourced

    identity do
      field :case_id, :id
    end

    state do
      field :name, :string
    end

    defapply Events.PlanOpened
    defapply Events.PlanRenamed
  end

  # A transactional write repo over a real table.
  defmodule PlanWriteRepo do
    alias Dobro.Runtime.TestRepo

    def transactional?, do: true

    def insert(%UnitOfWork{aggregate: plan}, _context) do
      TestRepo.query!(
        "INSERT INTO public.test_plans (case_id, name, version) VALUES ($1, $2, $3)",
        [plan.case_id, plan.name, plan.version]
      )

      {:ok, UnitOfWork.new(%{aggregate: plan, schema: %{case_id: plan.case_id}})}
    end

    def update(%UnitOfWork{aggregate: plan}, _context) do
      TestRepo.query!(
        "UPDATE public.test_plans SET name = $2, version = $3 WHERE case_id = $1",
        [plan.case_id, plan.name, plan.version]
      )

      {:ok, UnitOfWork.new(%{aggregate: plan, schema: %{case_id: plan.case_id}})}
    end
  end

  # A write repo over the network: it cannot join the transaction.
  defmodule RemotePlanWriteRepo do
    def transactional?, do: false
    def insert(unit_of_work, _context), do: {:ok, unit_of_work}
  end

  @tenant TenantContext.new(id: 9, identifier: "acme")
  @identity MessageIdentity.new!(%{id: "cmd-1", correlation_id: "corr-1"})
  @actor %{type: "user", id: 5, name: "Ada"}

  setup do
    previous_registry = Application.get_env(:dobro_spec, :adapter_registry)
    previous_write = Application.get_env(:dobro_spec, Dobro.Infra.Data.WriteRepo.Port)

    Application.put_env(:dobro_spec, :adapter_registry, Dobro.Runtime.TestAdapterRegistry)
    Application.put_env(:dobro_spec, Dobro.Infra.Data.WriteRepo.Port, PlanWriteRepo)

    on_exit(fn ->
      restore(:dobro_spec, :adapter_registry, previous_registry)
      restore(:dobro_spec, Dobro.Infra.Data.WriteRepo.Port, previous_write)
    end)

    :ok
  end

  defp strategies, do: Strategy.resolve(nil, [event_delivery_strategy: :none], Plan)

  defp commit(unit_of_work, events) do
    Commit.run(
      strategies(),
      unit_of_work,
      events,
      @tenant,
      @identity,
      unit_of_work.aggregate,
      actor: @actor
    )
  end

  defp open(case_id, name) do
    {:ok, %{value: plan, events: events}} =
      Plan.open(Plan.Open.new!(%{case_id: case_id, name: name}))

    commit(UnitOfWork.new(%{aggregate: plan, schema: nil}), events)
  end

  defp rename(%UnitOfWork{} = saved, name) do
    {:ok, %{value: plan, events: events}} =
      Plan.rename(saved.aggregate, Plan.Rename.new!(%{name: name}))

    commit(%{saved | aggregate: plan}, events)
  end

  defp history do
    %{rows: rows} =
      TestRepo.query!("""
      SELECT stream_name, event_number, event_type, tenant_id
        FROM event_store.domain_events ORDER BY event_number
      """)

    rows
  end

  defp plans, do: TestRepo.query!("SELECT case_id, name, version FROM public.test_plans").rows

  test "the strategy resolves from the aggregate's declaration" do
    assert strategies().persistence ==
             {Dobro.App.Command.PersistenceStrategy.Stateful, [event_store: true]}
  end

  test "the row and its events are saved together, dense on the aggregate's stream" do
    assert {:ok, saved, [opened]} = open(7, "Spring")
    assert {:ok, saved, [_renamed]} = rename(saved, "Summer")

    stream = EventStore.aggregate_stream_id(saved.aggregate, @tenant)
    assert stream == "#{Plan.__stream_name__()}/tenant:9/case_id:7"

    assert history() == [
             [stream, 1, "stateful_event_store.events.plan_opened", 9],
             [stream, 2, "stateful_event_store.events.plan_renamed", 9]
           ]

    assert plans() == [[7, "Summer", 2]]
    assert opened.metadata.causation_id == "cmd-1"
    assert opened.metadata.actor.name == "Ada"
  end

  test "replaying the stream rebuilds the saved aggregate" do
    assert {:ok, saved, _} = open(7, "Spring")
    assert {:ok, saved, _} = rename(saved, "Summer")

    stream = EventStore.aggregate_stream_id(saved.aggregate, @tenant)
    assert {:ok, replayed} = EventStore.replay(Plan, stream)
    assert replayed == saved.aggregate
  end

  test "a secret reaches the aggregate and the event, and is journaled as nil" do
    assert {:ok, saved, _} = open(7, "Spring")

    {:ok, %{value: plan, events: events}} =
      Plan.lock(saved.aggregate, Plan.Lock.new!(%{locked_by: "Ada", passcode: "1234"}))

    assert {:ok, saved, [locked]} = commit(%{saved | aggregate: plan}, events)

    # What is saved and what handlers are sent keep the field.
    assert Dobro.Domain.Secret.value(saved.aggregate.passcode) == "1234"
    assert Dobro.Domain.Secret.value(locked.payload.passcode) == "1234"

    %{rows: [[payload]]} =
      TestRepo.query!("SELECT payload FROM event_store.domain_events WHERE event_number = 2")

    assert payload == %{"case_id" => 7, "locked_by" => "Ada", "passcode" => nil}

    # So a replay has everything but the secret.
    stream = EventStore.aggregate_stream_id(saved.aggregate, @tenant)
    assert {:ok, replayed} = EventStore.replay(Plan, stream)
    assert replayed == %{saved.aggregate | passcode: nil}
  end

  test "an event-sourced aggregate refuses an event that carries a secret" do
    assert {:ok, saved, _} = open(12, "Spring")

    {:ok, %{value: plan, events: events}} =
      Plan.lock(saved.aggregate, Plan.Lock.new!(%{locked_by: "Ada", passcode: "1234"}))

    assert {:error, %Dobro.Error{reason: :event_sourced_needs_whole_payload}} =
             EventSourced.persist(
               UnitOfWork.new(%{aggregate: plan, schema: nil}),
               events,
               @tenant,
               @identity,
               []
             )

    assert [[_, 1, _, _]] = history()
  end

  test "a conflicting event number saves neither the row nor the event" do
    assert {:ok, saved, _} = open(8, "Spring")
    stream = EventStore.aggregate_stream_id(saved.aggregate, @tenant)

    # Another writer took event 2 on this stream.
    {:ok, %{events: [stale]}} =
      Plan.rename(saved.aggregate, Plan.Rename.new!(%{name: "Elsewhere"}))

    [stale] = EventEnrichment.stamp_metadata([stale], @identity, @tenant, actor: @actor)
    assert :ok = EventStore.append(stream, [stale])

    assert {:error, %Dobro.Error{reason: :concurrent_modification}} = rename(saved, "Summer")

    assert plans() == [[8, "Spring", 1]]

    assert [
             [_, 1, _, _],
             [_, 2, "stateful_event_store.events.plan_renamed", _]
           ] = history()
  end

  test "a write repo that cannot join the transaction is refused, and nothing is written" do
    Application.put_env(:dobro_spec, Dobro.Infra.Data.WriteRepo.Port, RemotePlanWriteRepo)

    assert {:error, %Dobro.Error{reason: :event_store_requires_transactional_persist}} =
             open(7, "Spring")

    assert history() == []
  end

  test "an event-sourced persist and a load name the same stream from the identity fields" do
    {:ok, %{value: plan, events: events}} =
      Plan.open(Plan.Open.new!(%{case_id: 11, name: "Spring"}))

    plan = struct(SourcedPlan, Map.from_struct(plan))
    events = EventEnrichment.stamp_metadata(events, @identity, @tenant, actor: @actor)

    assert {:ok, _unit_of_work, _events} =
             EventSourced.persist(
               UnitOfWork.new(%{aggregate: plan, schema: nil}),
               events,
               @tenant,
               @identity,
               []
             )

    # The load follows the aggregate's declaration: no option names the strategy.
    assert {:ok, %UnitOfWork{aggregate: loaded}} =
             Persistence.load(SourcedPlan, :get_by, %{case_id: 11}, @tenant)

    assert loaded == plan
    assert [[stream, 1, _, 9]] = history()
    assert stream == EventStore.aggregate_stream_id(plan, @tenant)
  end

  defp restore(app, key, nil), do: Application.delete_env(app, key)
  defp restore(app, key, value), do: Application.put_env(app, key, value)
end
