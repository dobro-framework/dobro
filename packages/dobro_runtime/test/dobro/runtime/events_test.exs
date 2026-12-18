defmodule Dobro.Runtime.EventsTest do
  use Dobro.Runtime.EventCase, async: false

  @moduletag capture_log: true

  alias Dobro.Infra.Data.{
    DomainEventOutboxSchema,
    EventInboxSchema,
    IntegrationDeadLetterSchema,
    IntegrationEventOutboxSchema
  }

  alias Dobro.Runtime.{Delivery, Events, Outbox}
  alias Dobro.Runtime.TestFixtures.Happened

  @stream "Test.Thing_events"
  @day :timer.hours(24)

  defmodule Recorder do
    use Dobro.App.EventHandler, stream_name: "Test.Thing_events"

    def handle(%Dobro.Runtime.TestFixtures.Happened{} = event) do
      Dobro.Runtime.EventCase.record_effect(__MODULE__, event.id)
    end
  end

  defmodule Slow do
    use Dobro.App.EventHandler, stream_name: "Test.Thing_events"

    def handle(%Dobro.Runtime.TestFixtures.Happened{} = event) do
      Process.sleep(20)
      Dobro.Runtime.EventCase.record_effect(__MODULE__, event.id)
    end
  end

  defmodule Wide do
    use Dobro.App.EventHandler, stream_name: "Test.Thing_events", concurrency: 4

    def handle(%Dobro.Runtime.TestFixtures.Happened{}), do: :ok
  end

  defmodule AfterSuccess do
    use Dobro.App.IntegrationEventHandler, patterns: ["tasks.#"]

    def __ack__, do: :after_success

    def handle(%{routing_key: _} = event) do
      Dobro.Runtime.EventCase.record_effect(__MODULE__, event.id)
    end
  end

  # Delivers every message twice, as a broker might after a crash.
  defmodule TwiceTransport do
    @behaviour Dobro.Runtime.Transport

    def child_specs(_subscriptions, _opts), do: []
    def redelivers?(_opts), do: true
    def reads_outbox?(_opts), do: true

    def drain(subscriptions, _opts, _timeout) do
      Enum.each(subscriptions, fn subscription ->
        ports = Events.ports(subscription.log)
        {outbox, outbox_opts} = ports.outbox
        {:ok, cursor} = outbox.ensure_cursor(subscription, outbox_opts)

        for message <- outbox.read(subscription, cursor, 100, include_own: true), _ <- 1..2 do
          Delivery.run(subscription, message,
            # A redelivering transport keeps no exact cursor; the inbox dedupes.
            advance: fn -> :ok end,
            record_failure: fn _ -> 1 end,
            inbox: ports.inbox,
            dead_letters: ports.dead_letters
          )
        end
      end)
    end
  end

  defmodule WriteOnlyOutbox do
    @behaviour Dobro.Runtime.Outbox
    def stage(_log, _events, _context, _opts), do: :ok
    def transactional?(_opts), do: true
  end

  describe "config!/1" do
    test "names a missing key" do
      configure_events(:integration, dead_letters: nil)

      assert_raise ArgumentError,
                   ~r/config :dobro_runtime, :integration_events, :dead_letters is required/,
                   fn -> Events.config!(:integration) end
    end

    test "requires retention on stores that keep rows" do
      configure_events(:domain, outbox: :postgres)

      assert_raise ArgumentError, ~r/:domain_events, :outbox: :retention is required/, fn ->
        Events.config!(:domain)
      end
    end

    test "requires prune_interval" do
      configure_events(:domain, prune_interval: nil)

      assert_raise ArgumentError, ~r/:prune_interval is required/, fn ->
        Events.config!(:domain)
      end
    end

    test "names the package a shortcut needs" do
      configure_events(:domain, transport: :kafka)

      assert_raise ArgumentError, ~r/:kafka requires dobro_kafka/, fn ->
        Events.config!(:domain)
      end
    end

    test "rejects concurrency above 1 on the core transport" do
      configure_events(:domain, transport: {:postgres, concurrency: 2})

      assert_raise ArgumentError, ~r/sharded concurrency is not available yet/, fn ->
        Events.config!(:domain)
      end
    end
  end

  describe "child_specs/0 checks" do
    test "a handler asking for concurrency above 1 is rejected" do
      register_handlers(domain: [Wide])

      assert_raise ArgumentError, ~r/Wide sets concurrency: 4.*at most 1/, fn ->
        Events.child_specs()
      end
    end

    test "a transport that delivers twice needs an inbox for :with_work handlers" do
      register_handlers(domain: [Recorder])
      configure_events(:domain, transport: TwiceTransport)

      assert_raise ArgumentError, ~r/need an inbox/, fn -> Events.child_specs() end
    end

    test "a transport that reads the outbox needs an outbox reader" do
      configure_events(:domain, outbox: WriteOnlyOutbox)

      assert_raise ArgumentError, ~r/does not implement the outbox reader callbacks/, fn ->
        Events.child_specs()
      end
    end

    test "both logs share one outbox listener, and manual mode starts nothing" do
      register_handlers(domain: [Recorder], integration: [AfterSuccess])
      assert Events.child_specs() == []

      configure_events(:domain, transport: {:postgres, concurrency: 1})
      configure_events(:integration, transport: {:postgres, concurrency: 1})

      ids = Enum.map(Events.child_specs(), & &1.id)
      assert Enum.count(ids, &(&1 == Dobro.Runtime.OutboxListener)) == 1
      assert {Dobro.Runtime.Events.Pruner, :domain} in ids
      assert {Dobro.Runtime.Events.CursorInit, :integration} in ids
    end
  end

  describe "inbox" do
    test "a transport that delivers twice applies each :with_work effect once" do
      register_handlers(domain: [Recorder])
      configure_events(:domain, transport: TwiceTransport, inbox: {:postgres, retention: @day})
      Events.init_cursors()

      ids = for _ <- 1..2, do: stage_domain(@stream, Happened.new())
      Events.drain_all()

      assert effects(Recorder) == ids
      assert TestRepo.aggregate(EventInboxSchema, :count) == 2
    end

    test "an :after_success handler is delivered at least once" do
      register_handlers(integration: [AfterSuccess])

      configure_events(:integration,
        transport: TwiceTransport,
        inbox: {:postgres, retention: @day}
      )

      Events.init_cursors()

      id = publish("tasks", "task_created")
      Events.drain_all()

      assert effects(AfterSuccess) == [id, id]
    end
  end

  describe "prune/1" do
    test "keeps rows a subscription with a cursor has not read, however old" do
      register_handlers(domain: [Recorder])
      Events.init_cursors()
      stage_domain(@stream, Happened.new())
      age_rows!(DomainEventOutboxSchema, 30)

      assert %{outbox: 0} = Events.prune(:domain)
      assert TestRepo.aggregate(DomainEventOutboxSchema, :count) == 1

      Events.drain_all()
      assert %{outbox: 1} = Events.prune(:domain)
    end

    test "keeps rows every subscription has read until they pass retention" do
      register_handlers(domain: [Recorder])
      Events.init_cursors()
      stage_domain(@stream, Happened.new())
      Events.drain_all()

      assert %{outbox: 0} = Events.prune(:domain)

      age_rows!(DomainEventOutboxSchema, 30)
      assert %{outbox: 1} = Events.prune(:domain)
    end

    test "is held back only by the slowest subscription's cursor" do
      register_handlers(domain: [Recorder, Slow])
      Events.init_cursors()
      [first, _second] = for _ <- 1..2, do: stage_domain(@stream, Happened.new())

      # Recorder reads both; Slow only the first.
      [recorder, slow] = Events.subscriptions(:domain)
      drain_one(recorder, 2)
      drain_one(slow, 1)
      assert effects(Slow) == [first]

      age_rows!(DomainEventOutboxSchema, 30)
      assert %{outbox: 1} = Events.prune(:domain)
      assert TestRepo.aggregate(DomainEventOutboxSchema, :count) == 1
    end

    test "a deleted handler's cursor and an unstarted subscription do not hold rows back" do
      register_handlers(domain: [Recorder])
      Events.init_cursors()
      stage_domain(@stream, Happened.new())
      Events.drain_all()

      # A cursor left by a handler that no longer exists, still at the start.
      TestRepo.query!(
        """
        INSERT INTO shared.integration_subscriptions
          (handler_module, log, pattern, last_xid, last_position, failure_count, inserted_at, updated_at)
        VALUES ('Gone', 'domain', $1, 0, 0, 0, now(), now())
        """,
        [@stream]
      )

      # A registered subscription that has not started yet.
      register_handlers(domain: [Recorder, Slow])

      age_rows!(DomainEventOutboxSchema, 30)
      assert %{outbox: 1} = Events.prune(:domain)
    end

    test "prunes integration rows nobody reads, dead letters and the inbox by age" do
      configure_events(:integration, inbox: {:postgres, retention: @day})
      publish("nobody", "listens")

      TestRepo.insert_all(IntegrationDeadLetterSchema, [
        %{
          handler_module: "H",
          pattern: "p",
          log: "integration",
          event_id: "1",
          inserted_at: days_ago(100)
        },
        %{
          handler_module: "H",
          pattern: "p",
          log: "integration",
          event_id: "2",
          inserted_at: DateTime.utc_now()
        }
      ])

      TestRepo.insert_all(EventInboxSchema, [
        %{handler_module: "H", log: "integration", event_id: "1", inserted_at: days_ago(2)},
        %{handler_module: "H", log: "integration", event_id: "2", inserted_at: DateTime.utc_now()}
      ])

      assert %{outbox: 0, dead_letters: 1, inbox: 1} = Events.prune(:integration)

      age_rows!(IntegrationEventOutboxSchema, 31)
      assert %{outbox: 1} = Events.prune(:integration)
    end

    test "discards one dead letter of a log, and only of that log" do
      {2, rows} =
        TestRepo.insert_all(
          IntegrationDeadLetterSchema,
          [
            %{
              handler_module: "H",
              pattern: "p",
              log: "integration",
              event_id: "1",
              inserted_at: DateTime.utc_now()
            },
            %{
              handler_module: "H",
              pattern: "p",
              log: "domain",
              event_id: "2",
              inserted_at: DateTime.utc_now()
            }
          ],
          returning: [:id]
        )

      [%{id: integration_id}, %{id: domain_id}] = rows

      assert {:error, :not_found} = Events.discard_dead_letter(:domain, integration_id)
      assert :ok = Events.discard_dead_letter(:integration, integration_id)
      assert {:error, :not_found} = Events.discard_dead_letter(:integration, integration_id)

      assert [%{id: ^domain_id}] = TestRepo.all(IntegrationDeadLetterSchema)
    end

    test "reports counts as telemetry" do
      ref = :telemetry_test.attach_event_handlers(self(), [[:dobro, :events, :prune]])
      Events.prune(:domain)

      assert_received {[:dobro, :events, :prune], ^ref, %{outbox: 0, inbox: 0, dead_letters: 0},
                       %{log: :domain}}
    end
  end

  describe "running mode" do
    @describetag :no_sandbox

    setup do
      share_connection()
      register_handlers(domain: [Recorder])
      configure_events(:domain, transport: {:postgres, concurrency: 1})
      Application.put_env(:dobro_runtime, :domain_poll_interval_ms, 60_000)
      on_exit(fn -> Application.delete_env(:dobro_runtime, :domain_poll_interval_ms) end)

      start_supervised!({Registry, keys: :unique, name: Dobro.Runtime.Registry})
      :ok
    end

    test "a committed insert wakes the poller through the outbox listener" do
      for spec <- Events.child_specs(), do: start_supervised!(spec)

      id = stage_domain(@stream, Happened.new())

      assert eventually(fn -> effects(Recorder) == [id] end)
    end

    test "two pollers on one subscription never apply an event twice" do
      Events.init_cursors()
      [subscription] = Events.subscriptions(:domain)
      ids = for _ <- 1..20, do: stage_domain(@stream, Happened.new())

      # Two nodes, with no lock between them.
      tasks =
        for _ <- 1..2 do
          Task.async(fn ->
            :ok = Ecto.Adapters.SQL.Sandbox.checkout(TestRepo, sandbox: false)
            Dobro.Runtime.Transport.Postgres.Poller.drain_inline(subscription)
          end)
        end

      Enum.each(tasks, &Task.await(&1, 15_000))
      Events.drain_all()

      assert effects(Recorder) == ids
    end
  end

  defmodule Thing do
    defstruct [:id]
    def __stream_name__, do: "Thing_events"
    def __identity_fields__, do: [:id]
  end

  test "the outbox strategy partitions a row by the aggregate instance's stream id" do
    tenant = %Dobro.App.Auth.TenantContext{id: 7}
    event = Happened.new()

    TestRepo.transaction(fn ->
      :ok =
        Dobro.Runtime.Command.EventDeliveryStrategy.Outbox.stage(
          [event],
          %{aggregate: %Thing{id: 3}, tenant: tenant},
          []
        )
    end)

    assert %{rows: [["Thing_events", "Thing_events/tenant:7/id:3"]]} =
             TestRepo.query!(
               "SELECT stream_name, partition_key FROM shared.domain_event_outbox WHERE event_payload->>'id' = $1",
               [event.id]
             )

    assert "Thing_events/tenant:7/id:3" ==
             Dobro.App.EventStore.aggregate_stream_id(%Thing{id: 3}, tenant)
  end

  test "partition_hash is stable for a key, however the row was written" do
    stage_domain(@stream, Happened.new(), partition_key: "Thing_events/tenant:7/id:3")

    TestRepo.query!("""
    INSERT INTO shared.domain_event_outbox (stream_name, event_payload, partition_key, inserted_at)
    VALUES ('raw', '{}', 'Thing_events/tenant:7/id:3', now())
    """)

    %{rows: rows} =
      TestRepo.query!("SELECT DISTINCT partition_hash FROM shared.domain_event_outbox")

    %{rows: [[expected]]} =
      TestRepo.query!(
        "SELECT ('x' || substr(md5('Thing_events/tenant:7/id:3'), 1, 8))::bit(32)::int"
      )

    assert rows == [[expected]]
  end

  test "staging outside a transaction raises" do
    assert_raise RuntimeError, ~r/must run inside a transaction/, fn ->
      Outbox.stage(:domain, [Happened.new()], %{stream_name: @stream})
    end
  end

  test "an integration event published twice is stored once" do
    id = publish("tasks", "task_created")
    assert publish("tasks", "task_created", %{id: id}) == id
    assert TestRepo.aggregate(IntegrationEventOutboxSchema, :count) == 1
  end

  defp drain_one(subscription, count) do
    {outbox, outbox_opts} = Events.ports(:domain).outbox
    {:ok, cursor} = outbox.ensure_cursor(subscription, outbox_opts)

    subscription
    |> outbox.read(cursor, count, include_own: true)
    |> Enum.reduce(cursor, fn message, expected ->
      :ok =
        Delivery.run(subscription, message,
          advance: fn -> outbox.advance(subscription, expected, message.cursor, outbox_opts) end,
          record_failure: fn _ -> 1 end,
          dead_letters: Events.ports(:domain).dead_letters
        )

      message.cursor
    end)
  end

  defp age_rows!(schema, days) do
    source = schema.__schema__(:source)

    TestRepo.query!(
      "UPDATE shared.#{source} SET inserted_at = inserted_at - make_interval(days => $1)",
      [days]
    )
  end

  defp days_ago(days), do: DateTime.add(DateTime.utc_now(), -days * 86_400, :second)

  defp eventually(fun, attempts \\ 50) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> Process.sleep(50) && eventually(fun, attempts - 1)
    end
  end
end
