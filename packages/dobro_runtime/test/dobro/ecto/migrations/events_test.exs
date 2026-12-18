defmodule Dobro.Ecto.Migrations.EventsTest do
  use Dobro.Runtime.EventCase, async: false

  @moduletag :no_sandbox

  alias Dobro.Ecto.Migrations.Events

  # Each migration runs in its own schema, so the shared tables are untouched.
  defmodule Step do
    use Ecto.Migration

    def up do
      %{direction: direction, opts: opts} = :persistent_term.get(__MODULE__)

      case direction do
        :up -> Events.up(opts)
        :down -> Events.down(opts)
      end
    end
  end

  setup do
    share_connection()

    on_exit(fn ->
      Ecto.Adapters.SQL.Sandbox.unboxed_run(TestRepo, fn ->
        for prefix <- ~w(mig_a mig_b mig_c mig_d mig_e mig_r mig_t) do
          TestRepo.query!("DROP SCHEMA IF EXISTS #{prefix} CASCADE")
        end
      end)
    end)
  end

  test "version 7 from empty matches each version in turn" do
    migrate(:up, "mig_a", 7)
    for version <- 1..7, do: migrate(:up, "mig_b", version)

    assert shape("mig_a") == shape("mig_b")
    assert version("mig_a") == 7
  end

  test "running up again changes nothing" do
    migrate(:up, "mig_a", 7)
    before = shape("mig_a")
    migrate(:up, "mig_a", 7)

    assert shape("mig_a") == before
  end

  test "version 3 drops the domain outbox's message_identity column and keeps its rows" do
    migrate(:up, "mig_a", 2)

    TestRepo.query!("""
    INSERT INTO mig_a.domain_event_outbox (stream_name, event_payload, message_identity, inserted_at)
    VALUES ('S', '{"id": "e-1"}', '{"id": "e-1"}', now())
    """)

    migrate(:up, "mig_a", 3)

    assert %{rows: [["S", %{"id" => "e-1"}]]} =
             TestRepo.query!("SELECT stream_name, event_payload FROM mig_a.domain_event_outbox")

    columns = Enum.map(shape("mig_a").columns, fn [table, column | _] -> {table, column} end)
    refute {"domain_event_outbox", "message_identity"} in columns
  end

  test "version 4 respells stored module names without Elixir., and down puts it back" do
    migrate(:up, "mig_a", 3)

    TestRepo.query!("""
    INSERT INTO mig_a.integration_subscriptions
      (handler_module, log, pattern, last_xid, last_position, failure_count, inserted_at, updated_at)
    VALUES ('Elixir.My.Handler', 'domain', 'Elixir.My.Thing_events', 0, 1, 0, now(), now()),
           ('Elixir.My.Listener', 'integration', 'my.#', 0, 1, 0, now(), now())
    """)

    TestRepo.query!("""
    INSERT INTO mig_a.event_inbox (handler_module, log, event_id, inserted_at)
    VALUES ('Elixir.My.Handler', 'domain', 'e-1', now())
    """)

    TestRepo.query!("""
    INSERT INTO mig_a.integration_dead_letters (handler_module, pattern, log, event_id, payload, inserted_at)
    VALUES ('Elixir.My.Handler', 'Elixir.My.Thing_events', 'domain', 'e-1',
            '{"id": "e-1", "event_type": "Elixir.My.Events.Happened"}', now()),
           ('Elixir.My.Listener', 'my.#', 'integration', 'i-1', '{"id": "i-1", "name": "happened"}', now())
    """)

    TestRepo.query!("""
    INSERT INTO mig_a.domain_event_outbox (stream_name, event_payload, inserted_at)
    VALUES ('Elixir.My.Thing_events/global/id:1', '{"id": "e-1", "event_type": "Elixir.My.Events.Happened"}', now())
    """)

    migrate(:up, "mig_a", 4)

    assert names("mig_a") == %{
             subscriptions: [["My.Handler", "My.Thing_events"], ["My.Listener", "my.#"]],
             inbox: [["My.Handler"]],
             dead_letters: [
               ["My.Handler", "My.Thing_events", "My.Events.Happened"],
               ["My.Listener", "my.#", nil]
             ],
             outbox: [["My.Thing_events/global/id:1", "My.Events.Happened"]]
           }

    migrate(:down, "mig_a", 3)

    assert names("mig_a") == %{
             subscriptions: [
               ["Elixir.My.Handler", "Elixir.My.Thing_events"],
               ["Elixir.My.Listener", "my.#"]
             ],
             inbox: [["Elixir.My.Handler"]],
             dead_letters: [
               ["Elixir.My.Handler", "Elixir.My.Thing_events", "Elixir.My.Events.Happened"],
               ["Elixir.My.Listener", "my.#", nil]
             ],
             outbox: [["Elixir.My.Thing_events/global/id:1", "Elixir.My.Events.Happened"]]
           }
  end

  test "version 5 respells declared names over module-derived ones, and down puts them back" do
    migrate(:up, "mig_r", 4)

    TestRepo.query!("""
    INSERT INTO mig_r.integration_subscriptions
      (handler_module, log, pattern, last_xid, last_position, failure_count, inserted_at, updated_at)
    VALUES ('My.Handler', 'domain', 'My.Thing_events', 0, 1, 0, now(), now()),
           ('My.Handler', 'domain', 'My.Other_events', 0, 1, 0, now(), now()),
           ('My.Listener', 'integration', 'my.#', 0, 1, 0, now(), now())
    """)

    TestRepo.query!("""
    INSERT INTO mig_r.integration_dead_letters (handler_module, pattern, log, event_id, payload, inserted_at)
    VALUES ('My.Handler', 'My.Thing_events', 'domain', 'e-1',
            '{"id": "e-1", "event_type": "My.Events.Happened"}', now())
    """)

    TestRepo.query!("""
    INSERT INTO mig_r.domain_event_outbox (stream_name, event_payload, inserted_at)
    VALUES ('My.Thing_events/global/id:1', '{"id": "e-1", "event_type": "My.Events.Happened"}', now()),
           ('My.Thing_events_more/global/id:1', '{"id": "e-2", "event_type": "My.Events.Happened.Twice"}', now())
    """)

    renames = %{
      streams: %{"My.Thing_events" => "my.thing"},
      events: %{"My.Events.Happened" => "my.happened"}
    }

    migrate(:up, "mig_r", 5, renames: renames)

    assert names("mig_r") == %{
             subscriptions: [
               ["My.Handler", "My.Other_events"],
               ["My.Handler", "my.thing"],
               ["My.Listener", "my.#"]
             ],
             inbox: [],
             dead_letters: [["My.Handler", "my.thing", "my.happened"]],
             outbox: [
               ["my.thing/global/id:1", "my.happened"],
               ["My.Thing_events_more/global/id:1", "My.Events.Happened.Twice"]
             ]
           }

    migrate(:down, "mig_r", 4, renames: renames)

    assert names("mig_r").outbox == [
             ["My.Thing_events/global/id:1", "My.Events.Happened"],
             ["My.Thing_events_more/global/id:1", "My.Events.Happened.Twice"]
           ]

    assert names("mig_r").dead_letters == [
             ["My.Handler", "My.Thing_events", "My.Events.Happened"]
           ]
  end

  test "version 6 respells the outbox's tenant partition tenant:<id>, and down puts it back" do
    migrate(:up, "mig_t", 5)

    TestRepo.query!("""
    INSERT INTO mig_t.domain_event_outbox (stream_name, event_payload, partition_key, inserted_at)
    VALUES ('my.thing', '{"id": "e-1"}', 'my.thing/id:61/id:1', now()),
           ('my.thing', '{"id": "e-2"}', 'my.thing/global/id:2', now()),
           ('my.thing', '{"id": "e-3"}', NULL, now())
    """)

    migrate(:up, "mig_t", 6)

    assert %{rows: [["my.thing/tenant:61/id:1", hash], ["my.thing/global/id:2", _], [nil, _]]} =
             TestRepo.query!(
               "SELECT partition_key, partition_hash FROM mig_t.domain_event_outbox ORDER BY id"
             )

    assert %{rows: [[^hash]]} =
             TestRepo.query!(
               "SELECT ('x' || substr(md5('my.thing/tenant:61/id:1'), 1, 8))::bit(32)::int"
             )

    migrate(:down, "mig_t", 5)

    assert %{rows: [["my.thing/id:61/id:1"], ["my.thing/global/id:2"], [nil]]} =
             TestRepo.query!("SELECT partition_key FROM mig_t.domain_event_outbox ORDER BY id")
  end

  test "version 7 adds the integration outbox's correlation_id, and down drops it" do
    migrate(:up, "mig_t", 6)
    refute {"integration_event_outbox", "correlation_id"} in columns("mig_t")

    migrate(:up, "mig_t", 7)
    assert {"integration_event_outbox", "correlation_id"} in columns("mig_t")

    migrate(:down, "mig_t", 6)
    refute {"integration_event_outbox", "correlation_id"} in columns("mig_t")
  end

  test "version 1 adopts tables created by hand, and version 2 keeps their data" do
    migrate(:up, "mig_c", 1)
    TestRepo.query!("COMMENT ON TABLE mig_c.domain_event_outbox IS NULL")

    TestRepo.query!("""
    INSERT INTO mig_c.domain_event_outbox (stream_name, event_payload, inserted_at)
    VALUES ('S', '{}', now())
    """)

    TestRepo.query!("""
    INSERT INTO mig_c.integration_subscriptions
      (handler_module, log, pattern, last_inserted_at, last_event_id, failure_count, inserted_at, updated_at)
    VALUES ('H', 'domain', 'S', now(), 41, 0, now(), now())
    """)

    # The same integration event published twice, as earlier redeliveries did.
    for _ <- 1..2 do
      TestRepo.query!("""
      INSERT INTO mig_c.integration_event_outbox (id, topic, event_name, routing_key, inserted_at)
      VALUES ('1b4d99e1-ac1c-0558-a0e1-ba271df926d0', 't', 'e', 't.e', now())
      """)
    end

    assert version("mig_c") == 0
    migrate(:up, "mig_c", 2)

    assert %{rows: [[1, 1]]} =
             TestRepo.query!("SELECT count(*), min(position) FROM mig_c.integration_event_outbox")

    assert version("mig_c") == 2
    assert %{rows: [[0]]} = TestRepo.query!("SELECT xid FROM mig_c.domain_event_outbox")

    assert %{rows: [[0, 41]]} =
             TestRepo.query!(
               "SELECT last_xid, last_position FROM mig_c.integration_subscriptions"
             )
  end

  test "down reverts each version, and down to 0 drops the tables" do
    migrate(:up, "mig_d", 4)
    migrate(:down, "mig_d", 2)
    migrate(:up, "mig_e", 2)

    assert shape("mig_d") == shape("mig_e")
    assert version("mig_d") == 2

    migrate(:down, "mig_d", 1)
    migrate(:up, "mig_c", 1)

    assert shape("mig_d") == shape("mig_c")
    assert version("mig_d") == 1

    migrate(:down, "mig_d", 0)
    assert shape("mig_d") == %{columns: [], indexes: []}
  end

  defp migrate(direction, prefix, version, opts \\ []) do
    opts =
      Keyword.merge(
        [prefix: prefix, version: version, renames: %{streams: %{}, events: %{}}],
        opts
      )

    :persistent_term.put(Step, %{direction: direction, opts: opts})
    number = System.unique_integer([:positive])

    # The migrator runs the migration in a task, on the test's shared connection.
    :ok = Ecto.Migrator.up(TestRepo, number, Step, log: false, migration_lock: false)
    TestRepo.query!("DELETE FROM schema_migrations WHERE version = $1", [number])
  end

  # The module names the event tables hold, in the order the rows were made.
  defp names(prefix) do
    rows = fn sql -> TestRepo.query!(String.replace(sql, "P.", "#{prefix}.")).rows end

    %{
      subscriptions:
        rows.(
          "SELECT handler_module, pattern FROM P.integration_subscriptions ORDER BY log, pattern"
        ),
      inbox: rows.("SELECT handler_module FROM P.event_inbox"),
      dead_letters:
        rows.(
          "SELECT handler_module, pattern, payload->>'event_type' FROM P.integration_dead_letters ORDER BY id"
        ),
      outbox:
        rows.(
          "SELECT stream_name, event_payload->>'event_type' FROM P.domain_event_outbox ORDER BY event_payload->>'id'"
        )
    }
  end

  defp columns(prefix) do
    TestRepo.query!(
      "SELECT table_name, column_name FROM information_schema.columns WHERE table_schema = $1",
      [prefix]
    ).rows
    |> Enum.map(&List.to_tuple/1)
  end

  defp version(prefix) do
    query = """
    SELECT d.description
      FROM pg_description d
      JOIN pg_class c ON c.oid = d.objoid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relname = 'domain_event_outbox' AND n.nspname = $1 AND d.objsubid = 0
    """

    case TestRepo.query!(query, [prefix]).rows do
      [["dobro_events:" <> version]] -> String.to_integer(version)
      _ -> 0
    end
  end

  defp shape(prefix) do
    columns =
      TestRepo.query!(
        """
        SELECT table_name, column_name, data_type, is_nullable, column_default, is_generated
          FROM information_schema.columns
         WHERE table_schema = $1
         ORDER BY table_name, column_name
        """,
        [prefix]
      ).rows
      |> Enum.map(fn row -> Enum.map(row, &normalize(&1, prefix)) end)

    indexes =
      TestRepo.query!(
        "SELECT indexname, indexdef FROM pg_indexes WHERE schemaname = $1 ORDER BY indexname",
        [prefix]
      ).rows
      |> Enum.map(fn row -> Enum.map(row, &normalize(&1, prefix)) end)

    %{columns: columns, indexes: indexes}
  end

  defp normalize(value, prefix) when is_binary(value), do: String.replace(value, prefix, "PREFIX")
  defp normalize(value, _prefix), do: value
end
