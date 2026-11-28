defmodule Dobro.Runtime.Transport.PostgresTest do
  use Dobro.Runtime.EventCase, async: false

  @moduletag capture_log: true

  alias Dobro.Infra.Data.{IntegrationDeadLetterSchema, IntegrationSubscriptionSchema}
  alias Dobro.Runtime.{Events, Outbox}
  alias Dobro.Runtime.TestFixtures.Happened

  @stream "Test.Thing_events"

  defmodule Recorder do
    use Dobro.App.EventHandler, stream_name: "Test.Thing_events"

    def handle(%Dobro.Runtime.TestFixtures.Happened{} = event) do
      Dobro.Runtime.EventCase.record_effect(__MODULE__, event.message_identity.id)
    end
  end

  defmodule Replayer do
    use Dobro.App.EventHandler, stream_name: "Test.Thing_events", start: :retained

    def handle(%Dobro.Runtime.TestFixtures.Happened{} = event) do
      Dobro.Runtime.EventCase.record_effect(__MODULE__, event.message_identity.id)
    end
  end

  defmodule Failing do
    use Dobro.App.EventHandler, stream_name: "Test.Thing_events"

    def handle(%Dobro.Runtime.TestFixtures.Happened{payload: %{fail: true}}), do: {:error, :nope}

    def handle(%Dobro.Runtime.TestFixtures.Happened{} = event) do
      Dobro.Runtime.EventCase.record_effect(__MODULE__, event.message_identity.id)
    end
  end

  defmodule Raising do
    use Dobro.App.EventHandler, stream_name: "Test.Thing_events"

    def handle(%Dobro.Runtime.TestFixtures.Happened{payload: %{fail: true}}), do: raise("boom")

    def handle(%Dobro.Runtime.TestFixtures.Happened{} = event) do
      Dobro.Runtime.EventCase.record_effect(__MODULE__, event.message_identity.id)
    end
  end

  defmodule TaskWatcher do
    use Dobro.App.IntegrationEventHandler, patterns: ["tasks.task_created"]

    def handle(%{routing_key: _} = event) do
      Dobro.Runtime.EventCase.record_effect(__MODULE__, event.id)
    end
  end

  describe "manual drain" do
    test "delivers a stream in order, to a handler whose cursor started before the writes" do
      register_handlers(domain: [Recorder])
      Events.init_cursors()

      ids = for n <- 1..3, do: stage_domain(@stream, Happened.new(%{n: n}))

      Events.drain_all()

      assert effects(Recorder) == ids
    end

    test "a new handler starts at the end, and start: :retained replays what is kept" do
      before = stage_domain(@stream, Happened.new())
      register_handlers(domain: [Recorder, Replayer])
      Events.init_cursors()
      later = stage_domain(@stream, Happened.new())

      Events.drain_all()

      assert effects(Recorder) == [later]
      assert effects(Replayer) == [before, later]
    end

    test "a handler that already has a cursor ignores start" do
      register_handlers(domain: [Replayer])
      Events.init_cursors()
      first = stage_domain(@stream, Happened.new())
      Events.drain_all()

      TestRepo.query!("DELETE FROM public.test_effects")
      second = stage_domain(@stream, Happened.new())
      Events.init_cursors()
      Events.drain_all()

      assert effects(Replayer) == [second]
      refute first == second
    end

    test "an integration handler gets only the events its pattern matches" do
      register_handlers(integration: [TaskWatcher])
      Events.init_cursors()

      created = publish("tasks", "task_created")
      _completed = publish("tasks", "task_completed")
      _other = publish("cases", "task_created")

      Events.drain_all()

      assert effects(TaskWatcher) == [created]

      # The cursor passed the task event the pattern does not take.
      %{rows: [[last]]} =
        TestRepo.query!(
          "SELECT max(position) FROM shared.integration_event_outbox WHERE topic = 'tasks'"
        )

      assert cursor_position(TaskWatcher, :integration, "tasks.task_created") == last
    end

    test "a failing handler is retried, then dead-lettered, and later events flow" do
      register_handlers(domain: [Failing])
      Events.init_cursors()

      bad = stage_domain(@stream, Happened.new(%{fail: true}))
      good = stage_domain(@stream, Happened.new())

      for _ <- 1..4, do: Events.drain_all()
      assert effects(Failing) == []

      Events.drain_all()

      assert effects(Failing) == [good]

      assert [%{log: "domain", event_id: ^bad, pattern: @stream}] =
               TestRepo.all(IntegrationDeadLetterSchema)
    end

    test "a raising handler counts as a failure" do
      register_handlers(domain: [Raising])
      Events.init_cursors()

      bad = stage_domain(@stream, Happened.new(%{fail: true}))
      good = stage_domain(@stream, Happened.new())

      for _ <- 1..5, do: Events.drain_all()

      assert effects(Raising) == [good]
      assert [%{event_id: ^bad, last_error: error}] = TestRepo.all(IntegrationDeadLetterSchema)
      assert error =~ "boom"
    end
  end

  describe "commit order" do
    @describetag :no_sandbox

    test "a transaction that commits late is still delivered" do
      register_handlers(domain: [Recorder])
      Events.init_cursors()
      parent = self()

      late =
        Task.async(fn ->
          :ok = Ecto.Adapters.SQL.Sandbox.checkout(TestRepo, sandbox: false)

          TestRepo.transaction(fn ->
            event = Happened.new(%{n: :late})

            Outbox.stage(:domain, [event], %{stream_name: @stream})
            send(parent, {:staged, event.message_identity.id})

            receive do
              :commit -> :ok
            end
          end)
        end)

      late_id =
        receive do
          {:staged, id} -> id
        end

      early = stage_domain(@stream, Happened.new(%{n: :early}))

      # The early row committed first, but the late transaction is still open.
      Events.drain_all()
      assert effects(Recorder) == []

      send(late.pid, :commit)
      Task.await(late)
      Events.drain_all()

      assert Enum.sort(effects(Recorder)) == Enum.sort([late_id, early])
    end

    test "a read-only transaction does not hold delivery back" do
      register_handlers(domain: [Recorder])
      Events.init_cursors()
      parent = self()

      reader =
        Task.async(fn ->
          :ok = Ecto.Adapters.SQL.Sandbox.checkout(TestRepo, sandbox: false)

          TestRepo.transaction(fn ->
            TestRepo.query!("SELECT 1")
            send(parent, :reading)

            receive do
              :done -> :ok
            end
          end)
        end)

      receive do
        :reading -> :ok
      end

      id = stage_domain(@stream, Happened.new())
      Events.drain_all()

      assert effects(Recorder) == [id]

      send(reader.pid, :done)
      Task.await(reader)
    end

    test "an open write transaction holds delivery back, and is named" do
      register_handlers(domain: [Recorder])
      Events.init_cursors()
      parent = self()

      writer =
        Task.async(fn ->
          :ok = Ecto.Adapters.SQL.Sandbox.checkout(TestRepo, sandbox: false)

          TestRepo.transaction(fn ->
            TestRepo.query!(
              "INSERT INTO public.test_effects (handler, event_id) VALUES ('other', 'x')"
            )

            send(parent, {:writing, TestRepo.query!("SELECT pg_backend_pid()").rows})

            receive do
              :done -> :ok
            end
          end)
        end)

      pid =
        receive do
          {:writing, [[pid]]} -> pid
        end

      id = stage_domain(@stream, Happened.new())
      Events.drain_all()
      assert effects(Recorder) == []

      assert %{pid: ^pid, age_ms: age} = Events.oldest_write_transaction()
      assert is_integer(age)

      send(writer.pid, :done)
      Task.await(writer)
      Events.drain_all()

      assert effects(Recorder) == [id]
    end
  end

  describe "cursors" do
    test "rows backfilled to xid 0 come before new rows" do
      register_handlers(domain: [Replayer])

      TestRepo.insert_all(Dobro.Infra.Data.DomainEventOutboxSchema, [
        old_row(@stream, "old")
      ])

      Events.init_cursors()
      new = stage_domain(@stream, Happened.new())
      Events.drain_all()

      assert effects(Replayer) == ["old", new]
    end

    test "a stale advance rolls the handler's writes back" do
      register_handlers(domain: [Recorder])
      Events.init_cursors()
      [subscription] = Events.subscriptions(:domain)
      stage_domain(@stream, Happened.new())

      {:ok, cursor} = Outbox.Postgres.ensure_cursor(subscription, [])
      [message] = Outbox.Postgres.read(subscription, cursor, 10, include_own: true)

      # Another delivery moves the cursor first.
      :ok = Outbox.Postgres.advance(subscription, cursor, message.cursor, [])

      assert :stale =
               Dobro.Runtime.Delivery.run(subscription, message,
                 advance: fn ->
                   Outbox.Postgres.advance(subscription, cursor, message.cursor, [])
                 end,
                 record_failure: fn _ -> flunk("a stale delivery is not a failure") end,
                 dead_letters: {Dobro.Runtime.DeadLetters.Postgres, []}
               )

      assert effects(Recorder) == []
    end
  end

  defp cursor_position(handler, log, key) do
    TestRepo.get_by!(IntegrationSubscriptionSchema,
      handler_module: to_string(handler),
      log: Atom.to_string(log),
      pattern: key
    ).last_position
  end

  defp old_row(stream, id) do
    event = %{
      Happened.new()
      | message_identity: Dobro.Domain.Messages.MessageIdentity.new!(%{id: id})
    }

    encoded = Dobro.App.DomainEventCodec.encode(event)

    %{
      stream_name: stream,
      event_payload: encoded,
      message_identity: encoded["message_identity"],
      xid: 0,
      inserted_at: NaiveDateTime.utc_now()
    }
  end
end
