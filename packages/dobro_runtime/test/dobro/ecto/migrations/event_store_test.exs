defmodule Dobro.Ecto.Migrations.EventStoreTest do
  use Dobro.Runtime.EventCase, async: false

  @moduletag :no_sandbox

  alias Dobro.Ecto.Migrations.EventStore

  # Each migration runs in its own schema, so the shared tables are untouched.
  defmodule Step do
    use Ecto.Migration

    def up do
      %{direction: direction, prefix: prefix, version: version} = :persistent_term.get(__MODULE__)

      case direction do
        :up -> EventStore.up(prefix: prefix, version: version)
        :down -> EventStore.down(prefix: prefix, version: version)
      end
    end
  end

  setup do
    share_connection()

    on_exit(fn ->
      Ecto.Adapters.SQL.Sandbox.unboxed_run(TestRepo, fn ->
        for prefix <- ~w(es_a es_b es_c) do
          TestRepo.query!("DROP SCHEMA IF EXISTS #{prefix} CASCADE")
        end
      end)
    end)
  end

  test "version 1 creates the table with one column per part, and up again changes nothing" do
    migrate(:up, "es_a", 1)
    before = shape("es_a")

    columns = Enum.map(before.columns, fn [_table, column | _] -> column end)

    assert columns == ~w(event_id event_number event_type id inserted_at metadata
                        occurred_at payload stream_name tenant_id)

    assert version("es_a") == 1

    migrate(:up, "es_a", 1)
    assert shape("es_a") == before
  end

  test "version 1 adopts a table created by hand, into the same shape" do
    TestRepo.query!("CREATE SCHEMA es_b")

    TestRepo.query!("""
    CREATE TABLE es_b.domain_events (
      id bigserial PRIMARY KEY,
      stream_name text NOT NULL,
      event_number bigint NOT NULL,
      event_type text NOT NULL,
      event_payload jsonb NOT NULL,
      message_identity jsonb,
      version bigint,
      inserted_at timestamp(6) NOT NULL
    )
    """)

    TestRepo.query!(
      "CREATE UNIQUE INDEX domain_events_stream_name_event_number_index ON es_b.domain_events (stream_name, event_number)"
    )

    TestRepo.query!(
      "CREATE INDEX domain_events_stream_name_index ON es_b.domain_events (stream_name)"
    )

    assert version("es_b") == 0
    migrate(:up, "es_b", 1)
    migrate(:up, "es_a", 1)

    assert shape("es_b") == shape("es_a")
    assert version("es_b") == 1
  end

  test "version 2 respells stream names and event types without Elixir., and down puts it back" do
    migrate(:up, "es_c", 1)

    TestRepo.query!("""
    INSERT INTO es_c.domain_events
      (event_id, stream_name, event_number, event_type, payload, metadata, occurred_at, inserted_at)
    VALUES ('e-1', 'Elixir.My.Thing_events/global/id:1', 1, 'Elixir.My.Events.Happened', '{}', '{}', now(), now())
    """)

    migrate(:up, "es_c", 2)
    assert version("es_c") == 2

    assert %{rows: [["My.Thing_events/global/id:1", "My.Events.Happened"]]} =
             TestRepo.query!("SELECT stream_name, event_type FROM es_c.domain_events")

    migrate(:down, "es_c", 1)

    assert %{rows: [["Elixir.My.Thing_events/global/id:1", "Elixir.My.Events.Happened"]]} =
             TestRepo.query!("SELECT stream_name, event_type FROM es_c.domain_events")
  end

  test "down to 0 drops the table" do
    migrate(:up, "es_c", 2)
    migrate(:down, "es_c", 0)

    assert shape("es_c") == %{columns: [], indexes: []}
  end

  defp migrate(direction, prefix, version) do
    :persistent_term.put(Step, %{direction: direction, prefix: prefix, version: version})
    number = System.unique_integer([:positive])

    :ok = Ecto.Migrator.up(TestRepo, number, Step, log: false, migration_lock: false)
    TestRepo.query!("DELETE FROM schema_migrations WHERE version = $1", [number])
  end

  defp version(prefix) do
    query = """
    SELECT d.description
      FROM pg_description d
      JOIN pg_class c ON c.oid = d.objoid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relname = 'domain_events' AND n.nspname = $1 AND d.objsubid = 0
    """

    case TestRepo.query!(query, [prefix]).rows do
      [["dobro_event_store:" <> version]] -> String.to_integer(version)
      _ -> 0
    end
  end

  defp shape(prefix) do
    columns =
      TestRepo.query!(
        """
        SELECT table_name, column_name, data_type, is_nullable, column_default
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
