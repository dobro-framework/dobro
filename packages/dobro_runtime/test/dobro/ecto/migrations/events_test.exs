defmodule Dobro.Ecto.Migrations.EventsTest do
  use Dobro.Runtime.EventCase, async: false

  @moduletag :no_sandbox

  alias Dobro.Ecto.Migrations.Events

  # Each migration runs in its own schema, so the shared tables are untouched.
  defmodule Step do
    use Ecto.Migration

    def up do
      %{direction: direction, prefix: prefix, version: version} = :persistent_term.get(__MODULE__)

      case direction do
        :up -> Events.up(prefix: prefix, version: version)
        :down -> Events.down(prefix: prefix, version: version)
      end
    end
  end

  setup do
    share_connection()

    on_exit(fn ->
      Ecto.Adapters.SQL.Sandbox.unboxed_run(TestRepo, fn ->
        for prefix <- ~w(mig_a mig_b mig_c mig_d mig_e) do
          TestRepo.query!("DROP SCHEMA IF EXISTS #{prefix} CASCADE")
        end
      end)
    end)
  end

  test "version 3 from empty matches each version in turn" do
    migrate(:up, "mig_a", 3)
    migrate(:up, "mig_b", 1)
    migrate(:up, "mig_b", 2)
    migrate(:up, "mig_b", 3)

    assert shape("mig_a") == shape("mig_b")
    assert version("mig_a") == 3
  end

  test "running up again changes nothing" do
    migrate(:up, "mig_a", 3)
    before = shape("mig_a")
    migrate(:up, "mig_a", 3)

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
    migrate(:up, "mig_d", 3)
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

  defp migrate(direction, prefix, version) do
    :persistent_term.put(Step, %{direction: direction, prefix: prefix, version: version})
    number = System.unique_integer([:positive])

    # The migrator runs the migration in a task, on the test's shared connection.
    :ok = Ecto.Migrator.up(TestRepo, number, Step, log: false, migration_lock: false)
    TestRepo.query!("DELETE FROM schema_migrations WHERE version = $1", [number])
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
