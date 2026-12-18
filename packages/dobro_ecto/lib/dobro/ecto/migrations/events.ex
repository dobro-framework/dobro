defmodule Dobro.Ecto.Migrations.Events do
  @moduledoc """
  Versioned migrations for Dobro's event tables: the domain and integration
  outboxes, the subscription cursors, the inbox and the dead letters.

  A host application adds one migration that calls this module, and a new
  migration whenever Dobro's version goes up:

      defmodule MyApp.Repo.Migrations.DobroEventsV3 do
        use Ecto.Migration

        def up, do: Dobro.Ecto.Migrations.Events.up(version: 7)
        def down, do: Dobro.Ecto.Migrations.Events.down(version: 6)
      end

  `up(version: n)` brings the tables to version `n`. `down(version: n)` takes
  them back down to version `n` (`0` drops them). The version reached is kept
  in a comment on the domain outbox table, so running `up` twice is harmless.

  Versions:

  1. The tables as they were before versioning. Every statement is
     `IF NOT EXISTS`, so an application that created them by hand adopts them.
  2. Commit-safe reads (`xid`), partitioning columns, cursors as
     `(last_xid, last_position)` for both logs, a unique integration event id
     (repeated copies of an event, from earlier redeliveries, are deleted,
     keeping the first), a text dead-letter event id, the inbox, and indexes
     for pruning. The old relay columns (`claimed_at`, `processed_at`) go.
  3. The domain outbox's `message_identity` column goes: an event's id and
     provenance are in the encoded event (`event_payload`), as `id` and
     `metadata`.
  4. Module names stored as `inspect/1` spells them, without the `Elixir.`
     prefix the atom's text carries: stream names, `event_type` in encoded
     events, handler modules and patterns of cursors, the inbox and dead
     letters.
  5. Declared names (`Dobro.Domain.Names`): every stream name and
     `event_type` an aggregate or event declares replaces the module's name
     (the rows' name before names were declared) in the outbox, the cursors and the dead letters. The renames come
     from the modules loaded when the migration runs (`Names.renames/0`), or
     from `renames:` (`%{streams: %{old => new}, events: %{old => new}}`).
  6. The domain outbox's `partition_key` spells its tenant partition
     `tenant:<id>` (`people.person/tenant:2/id:353`) in place of `id:<id>`, as
     stream names do from `Dobro.Ecto.Migrations.EventStore` version 4.
  7. An integration event carries its domain event's `correlation_id`
     beside its `causation_id`, so a handler reacting to it can carry the
     correlation on.

  Every statement takes `prefix:` (default `"shared"`).
  """

  use Ecto.Migration

  alias Dobro.Domain.Names

  @current_version 7
  @default_prefix "shared"
  @version_table "domain_event_outbox"

  @doc "The latest version this module can migrate to."
  @spec current_version() :: pos_integer()
  def current_version, do: @current_version

  @doc "Migrates up to `version:` (default: the latest)."
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix, @default_prefix)
    target = Keyword.get(opts, :version, @current_version)
    current = migrated_version(prefix)

    if current < target do
      Enum.each((current + 1)..target, &change(&1, :up, prefix, opts))
      record_version(target, prefix)
    end

    :ok
  end

  @doc "Migrates down to `version:` (default `0`, which drops every table)."
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix, @default_prefix)
    target = Keyword.get(opts, :version, 0)
    current = migrated_version(prefix)

    if current > target do
      Enum.each(current..(target + 1)//-1, &change(&1, :down, prefix, opts))
      if target > 0, do: record_version(target, prefix)
    end

    :ok
  end

  @doc """
  The version recorded on the tables, or `0` when there is none.

  Tables created by hand before versioning have no comment and report `0`;
  version 1 adopts them.
  """
  def migrated_version(prefix \\ @default_prefix) do
    query = """
    SELECT description
      FROM pg_catalog.pg_description d
      JOIN pg_catalog.pg_class c ON c.oid = d.objoid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relname = $1 AND n.nspname = $2 AND d.objsubid = 0
    """

    case repo().query(query, [@version_table, prefix], log: false) do
      {:ok, %{rows: [["dobro_events:" <> version]]}} -> String.to_integer(version)
      _ -> 0
    end
  end

  defp record_version(version, prefix) do
    execute("COMMENT ON TABLE #{prefix}.#{@version_table} IS 'dobro_events:#{version}'")
  end

  # Version 1: the tables before versioning.

  defp change(1, :up, prefix) do
    execute("CREATE SCHEMA IF NOT EXISTS #{prefix}")

    create_if_not_exists table(:domain_event_outbox, prefix: prefix) do
      add :stream_name, :text, null: false
      add :event_payload, :map, null: false
      add :message_identity, :map
      add :processed_at, :naive_datetime_usec
      add :claimed_at, :naive_datetime_usec

      timestamps(updated_at: false, type: :naive_datetime_usec)
    end

    alter table(:domain_event_outbox, prefix: prefix) do
      add_if_not_exists :claimed_at, :naive_datetime_usec
    end

    create_if_not_exists index(:domain_event_outbox, [:processed_at], prefix: prefix)
    create_if_not_exists index(:domain_event_outbox, [:stream_name, :inserted_at], prefix: prefix)

    create_if_not_exists table(:integration_event_outbox, primary_key: false, prefix: prefix) do
      add :position, :bigserial, primary_key: true
      add :id, :uuid, null: false
      add :topic, :text, null: false
      add :event_name, :text, null: false
      add :routing_key, :text, null: false
      add :payload, :map, null: false, default: %{}
      add :causation_id, :uuid
      add :partition_key, :text
      add :subject_type, :text
      add :subject_id, :text
      add :occurred_at, :utc_datetime_usec

      timestamps(updated_at: false, type: :utc_datetime_usec)
    end

    create_if_not_exists index(:integration_event_outbox, [:routing_key], prefix: prefix)
    create_if_not_exists index(:integration_event_outbox, [:topic, :position], prefix: prefix)

    create_if_not_exists table(:integration_subscriptions, primary_key: false, prefix: prefix) do
      add :handler_module, :text, null: false, primary_key: true
      add :log, :text, null: false, primary_key: true
      add :pattern, :text, null: false, primary_key: true
      add :last_position, :bigint
      add :last_inserted_at, :naive_datetime_usec
      add :last_event_id, :bigint
      add :failure_count, :integer, null: false, default: 0
      add :last_error, :text

      timestamps(type: :utc_datetime_usec)
    end

    create_if_not_exists table(:integration_dead_letters, prefix: prefix) do
      add :handler_module, :text, null: false
      add :pattern, :text, null: false
      add :log, :text, null: false
      add :event_id, :uuid
      add :payload, :map
      add :last_error, :text

      timestamps(updated_at: false, type: :utc_datetime_usec)
    end
  end

  defp change(1, :down, prefix) do
    drop_if_exists table(:integration_dead_letters, prefix: prefix)
    drop_if_exists table(:integration_subscriptions, prefix: prefix)
    drop_if_exists table(:integration_event_outbox, prefix: prefix)
    drop_if_exists table(:domain_event_outbox, prefix: prefix)
  end

  # Version 2: commit-safe reads, partitioning, inbox, pruning indexes.

  defp change(2, :up, prefix) do
    for table <- ["integration_event_outbox", "domain_event_outbox"] do
      add_xid(prefix, table)
    end

    alter table(:domain_event_outbox, prefix: prefix) do
      add :partition_key, :text
    end

    for table <- ["integration_event_outbox", "domain_event_outbox"] do
      execute("""
      ALTER TABLE #{prefix}.#{table}
        ADD COLUMN partition_hash integer
        GENERATED ALWAYS AS (#{partition_hash_sql()}) STORED
      """)
    end

    # Before ids were unique, a redelivered domain event could publish the same
    # integration event twice. Keep the first copy of each.
    execute("""
    DELETE FROM #{prefix}.integration_event_outbox later
     USING #{prefix}.integration_event_outbox first
     WHERE later.id = first.id AND later.position > first.position
    """)

    drop_if_exists index(:integration_event_outbox, [:topic, :position], prefix: prefix)
    create unique_index(:integration_event_outbox, [:id], prefix: prefix)
    create index(:integration_event_outbox, [:topic, :xid, :position], prefix: prefix)
    create index(:integration_event_outbox, [:inserted_at], prefix: prefix)

    drop_if_exists index(:domain_event_outbox, [:processed_at], prefix: prefix)
    create index(:domain_event_outbox, [:stream_name, :xid, :id], prefix: prefix)

    alter table(:domain_event_outbox, prefix: prefix) do
      remove :processed_at
      remove :claimed_at
    end

    # Domain cursors were (inserted_at, id). Backfilled rows all have xid 0, so
    # (0, id) keeps their order ahead of every new row.
    alter table(:integration_subscriptions, prefix: prefix) do
      add :last_xid, :bigint
    end

    execute(
      "UPDATE #{prefix}.integration_subscriptions SET last_position = last_event_id WHERE log = 'domain'"
    )

    execute(
      "UPDATE #{prefix}.integration_subscriptions SET last_xid = 0 WHERE last_position IS NOT NULL"
    )

    alter table(:integration_subscriptions, prefix: prefix) do
      remove :last_inserted_at
      remove :last_event_id
    end

    execute(
      "ALTER TABLE #{prefix}.integration_dead_letters ALTER COLUMN event_id TYPE text USING event_id::text"
    )

    create index(:integration_dead_letters, [:inserted_at], prefix: prefix)

    create table(:event_inbox, primary_key: false, prefix: prefix) do
      add :handler_module, :text, null: false, primary_key: true
      add :log, :text, null: false, primary_key: true
      add :event_id, :text, null: false, primary_key: true

      timestamps(updated_at: false, type: :utc_datetime_usec)
    end

    create index(:event_inbox, [:inserted_at], prefix: prefix)
  end

  defp change(2, :down, prefix) do
    drop_if_exists table(:event_inbox, prefix: prefix)
    drop_if_exists index(:integration_dead_letters, [:inserted_at], prefix: prefix)

    execute("""
    ALTER TABLE #{prefix}.integration_dead_letters ALTER COLUMN event_id TYPE uuid
      USING CASE
        WHEN event_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        THEN event_id::uuid
      END
    """)

    alter table(:integration_subscriptions, prefix: prefix) do
      add :last_inserted_at, :naive_datetime_usec
      add :last_event_id, :bigint
    end

    execute(
      "UPDATE #{prefix}.integration_subscriptions SET last_event_id = last_position, last_position = NULL WHERE log = 'domain'"
    )

    alter table(:integration_subscriptions, prefix: prefix) do
      remove :last_xid
    end

    alter table(:domain_event_outbox, prefix: prefix) do
      add :processed_at, :naive_datetime_usec
      add :claimed_at, :naive_datetime_usec
    end

    drop_if_exists index(:domain_event_outbox, [:stream_name, :xid, :id], prefix: prefix)
    create_if_not_exists index(:domain_event_outbox, [:processed_at], prefix: prefix)

    drop_if_exists index(:integration_event_outbox, [:inserted_at], prefix: prefix)
    drop_if_exists index(:integration_event_outbox, [:topic, :xid, :position], prefix: prefix)
    drop_if_exists index(:integration_event_outbox, [:id], prefix: prefix)
    create_if_not_exists index(:integration_event_outbox, [:topic, :position], prefix: prefix)

    for table <- ["integration_event_outbox", "domain_event_outbox"] do
      execute("ALTER TABLE #{prefix}.#{table} DROP COLUMN IF EXISTS partition_hash")
      execute("ALTER TABLE #{prefix}.#{table} DROP COLUMN IF EXISTS xid")
    end

    alter table(:domain_event_outbox, prefix: prefix) do
      remove :partition_key
    end
  end

  # Version 3: the event's identity and provenance live in the encoded event.

  defp change(3, :up, prefix) do
    execute("ALTER TABLE #{prefix}.domain_event_outbox DROP COLUMN IF EXISTS message_identity")
  end

  defp change(3, :down, prefix) do
    alter table(:domain_event_outbox, prefix: prefix) do
      add_if_not_exists :message_identity, :map
    end
  end

  # Version 4: module names without the `Elixir.` prefix.

  defp change(4, :up, prefix) do
    strip = &"regexp_replace(#{&1}, '^Elixir\\.', '')"

    execute("""
    UPDATE #{prefix}.integration_subscriptions
       SET handler_module = #{strip.("handler_module")}, pattern = #{strip.("pattern")}
    """)

    execute("UPDATE #{prefix}.event_inbox SET handler_module = #{strip.("handler_module")}")

    execute("""
    UPDATE #{prefix}.integration_dead_letters
       SET handler_module = #{strip.("handler_module")},
           pattern = #{strip.("pattern")},
           payload = #{strip_event_type("payload", strip)}
    """)

    execute("""
    UPDATE #{prefix}.domain_event_outbox
       SET stream_name = #{strip.("stream_name")},
           event_payload = #{strip_event_type("event_payload", strip)}
    """)
  end

  defp change(4, :down, prefix) do
    prepend = &"CASE WHEN (#{&1}) LIKE 'Elixir.%' THEN (#{&1}) ELSE 'Elixir.' || (#{&1}) END"

    execute("""
    UPDATE #{prefix}.integration_subscriptions
       SET handler_module = #{prepend.("handler_module")},
           pattern = CASE WHEN log = 'domain' THEN #{prepend.("pattern")} ELSE pattern END
    """)

    execute("UPDATE #{prefix}.event_inbox SET handler_module = #{prepend.("handler_module")}")

    execute("""
    UPDATE #{prefix}.integration_dead_letters
       SET handler_module = #{prepend.("handler_module")},
           pattern = CASE WHEN log = 'domain' THEN #{prepend.("pattern")} ELSE pattern END,
           payload = #{strip_event_type("payload", prepend)}
    """)

    execute("""
    UPDATE #{prefix}.domain_event_outbox
       SET stream_name = #{prepend.("stream_name")},
           event_payload = #{strip_event_type("event_payload", prepend)}
    """)
  end

  # Version 7: integration events carry their correlation.

  defp change(7, :up, prefix) do
    alter table(:integration_event_outbox, prefix: prefix) do
      add_if_not_exists :correlation_id, :text
    end
  end

  defp change(7, :down, prefix) do
    execute("ALTER TABLE #{prefix}.integration_event_outbox DROP COLUMN IF EXISTS correlation_id")
  end

  # Version 6: the tenant partition spelled `tenant:<id>`.

  defp change(6, :up, prefix) do
    execute(
      "UPDATE #{prefix}.domain_event_outbox SET partition_key = #{respell_partition("partition_key", "id", "tenant")}"
    )
  end

  defp change(6, :down, prefix) do
    execute(
      "UPDATE #{prefix}.domain_event_outbox SET partition_key = #{respell_partition("partition_key", "tenant", "id")}"
    )
  end

  # Version 5: declared names replace the modules' names.

  defp change(5, :up, prefix, opts), do: respell(prefix, renames(opts))
  defp change(5, :down, prefix, opts), do: respell(prefix, invert(renames(opts)))

  defp change(version, direction, prefix, _opts), do: change(version, direction, prefix)

  defp renames(opts), do: Keyword.get_lazy(opts, :renames, &Names.renames/0)

  defp respell(prefix, %{streams: streams, events: events}) do
    for {old, new} <- streams do
      repo().query!(
        "UPDATE #{prefix}.domain_event_outbox SET stream_name = #{rename_stream("stream_name")}" <>
          " WHERE #{heads_stream("stream_name")}",
        [old, new],
        log: false
      )

      repo().query!(
        "UPDATE #{prefix}.integration_subscriptions SET pattern = $2 WHERE log = 'domain' AND pattern = $1",
        [old, new],
        log: false
      )

      repo().query!(
        "UPDATE #{prefix}.integration_dead_letters SET pattern = $2 WHERE log = 'domain' AND pattern = $1",
        [old, new],
        log: false
      )
    end

    for {old, new} <- events do
      repo().query!(
        "UPDATE #{prefix}.domain_event_outbox SET event_payload = #{rename_event_type("event_payload")}" <>
          " WHERE event_payload->>'event_type' = $1",
        [old, new],
        log: false
      )

      repo().query!(
        "UPDATE #{prefix}.integration_dead_letters SET payload = #{rename_event_type("payload")}" <>
          " WHERE log = 'domain' AND payload->>'event_type' = $1",
        [old, new],
        log: false
      )
    end

    :ok
  end

  @doc false
  # `$1` heads the stream name: it is the name, or the name before a `/`.
  def heads_stream(column), do: "(#{column} = $1 OR left(#{column}, length($1) + 1) = $1 || '/')"

  @doc false
  # The stream name with `$1` at its head replaced by `$2`.
  def rename_stream(column), do: "$2 || substr(#{column}, length($1) + 1)"

  @doc false
  # The JSON column with its `event_type` set to `$2`.
  def rename_event_type(column), do: "jsonb_set(#{column}, '{event_type}', to_jsonb($2::text))"

  @doc false
  # The stream-shaped column (`<stream>/<partition>/<identity>`) with a
  # partition `<from>:<value>` respelled `<to>:<value>`.
  def respell_partition(column, from, to),
    do: "regexp_replace(#{column}, '^([^/]*)/#{from}:', '\\1/#{to}:')"

  @doc false
  def invert(%{streams: streams, events: events}),
    do: %{
      streams: Map.new(streams, fn {old, new} -> {new, old} end),
      events: Map.new(events, fn {old, new} -> {new, old} end)
    }

  # The JSON column with its `event_type` respelled by `respell`, when it has one.
  defp strip_event_type(column, respell) do
    """
    CASE WHEN #{column} ? 'event_type'
         THEN jsonb_set(#{column}, '{event_type}', to_jsonb(#{respell.("#{column}->>'event_type'")}))
         ELSE #{column} END
    """
  end

  # Existing rows get xid 0, so they sort before every new row.
  defp add_xid(prefix, table) do
    execute("ALTER TABLE #{prefix}.#{table} ADD COLUMN xid bigint")
    execute("UPDATE #{prefix}.#{table} SET xid = 0")

    execute("""
    ALTER TABLE #{prefix}.#{table}
      ALTER COLUMN xid SET DEFAULT (pg_current_xact_id()::text::bigint),
      ALTER COLUMN xid SET NOT NULL
    """)
  end

  @doc """
  SQL for a stable 32-bit hash of `partition_key`.

  Postgres's own `hashtext` is not guaranteed stable across versions, so the
  hash is the first 32 bits of the key's MD5. Any writer gets the same value,
  because the column is generated.
  """
  def partition_hash_sql do
    "('x' || substr(md5(coalesce(partition_key, '')), 1, 8))::bit(32)::int"
  end
end
