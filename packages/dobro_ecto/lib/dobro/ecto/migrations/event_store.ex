defmodule Dobro.Ecto.Migrations.EventStore do
  @moduledoc """
  Versioned migration for Dobro's event store, the `domain_events` table that
  `Dobro.App.EventStore` appends to.

  A host application adds one migration that calls this module, and a new
  migration whenever Dobro's version goes up:

      defmodule MyApp.Repo.Migrations.AddDobroEventStore do
        use Ecto.Migration

        def up, do: Dobro.Ecto.Migrations.EventStore.up(version: 4)
        def down, do: Dobro.Ecto.Migrations.EventStore.down(version: 3)
      end

  `up(version: n)` brings the table to version `n`. `down(version: n)` takes it
  back down to version `n` (`0` drops it). The version reached is kept in a
  comment on the table, so running `up` twice is harmless.

  Versions:

  1. One row per event, one column per part: `event_id`, `stream_name`,
     `event_number`, `event_type`, `payload`, `metadata`, with `tenant_id` and
     `occurred_at` promoted from the metadata. A table created by hand before
     this module (the whole encoded event in `event_payload`, beside
     `message_identity` and `version`) is adopted: the new columns are added
     and the old ones dropped. That table was never written to; one holding
     rows fails on the not-null columns, deliberately.
  2. `stream_name` and `event_type` spelled as `inspect/1` spells a module,
     without the `Elixir.` prefix the atom's text carries.
  3. Declared names (`Dobro.Domain.Names`): every stream name and
     `event_type` an aggregate or event declares replaces the module's name
     (the rows' name before names were declared). The renames come from the modules loaded when the migration runs
     (`Names.renames/0`), or from `renames:` (`%{streams: %{old => new},
     events: %{old => new}}`).
  4. A stream's tenant partition spelled `tenant:<id>` (`people.person/tenant:2/id:353`)
     in place of `id:<id>`, so it reads as the tenant and not as a second identity.

  Every statement takes `prefix:` (default `"event_store"`).
  """

  use Ecto.Migration

  alias Dobro.Domain.Names
  alias Dobro.Ecto.Migrations.Events

  @current_version 4
  @default_prefix "event_store"
  @table "domain_events"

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

  @doc "Migrates down to `version:` (default `0`, which drops the table)."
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
  The version recorded on the table, or `0` when there is none.

  A table created by hand before versioning has no comment and reports `0`;
  version 1 adopts it.
  """
  def migrated_version(prefix \\ @default_prefix) do
    query = """
    SELECT description
      FROM pg_catalog.pg_description d
      JOIN pg_catalog.pg_class c ON c.oid = d.objoid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relname = $1 AND n.nspname = $2 AND d.objsubid = 0
    """

    case repo().query(query, [@table, prefix], log: false) do
      {:ok, %{rows: [["dobro_event_store:" <> version]]}} -> String.to_integer(version)
      _ -> 0
    end
  end

  defp record_version(version, prefix) do
    execute("COMMENT ON TABLE #{prefix}.#{@table} IS 'dobro_event_store:#{version}'")
  end

  # Version 1: one column per part of the event.

  defp change(1, :up, prefix) do
    execute("CREATE SCHEMA IF NOT EXISTS #{prefix}")

    create_if_not_exists table(:domain_events, prefix: prefix) do
      add :event_id, :text, null: false
      add :stream_name, :text, null: false
      add :event_number, :bigint, null: false
      add :event_type, :text, null: false
      add :payload, :map, null: false
      add :metadata, :map, null: false
      add :tenant_id, :bigint
      add :occurred_at, :utc_datetime_usec, null: false

      timestamps(updated_at: false, type: :naive_datetime_usec)
    end

    # A table made by hand before this module: add what it lacks, drop what
    # held the whole encoded event.
    alter table(:domain_events, prefix: prefix) do
      add_if_not_exists :event_id, :text, null: false
      add_if_not_exists :payload, :map, null: false
      add_if_not_exists :metadata, :map, null: false
      add_if_not_exists :tenant_id, :bigint
      add_if_not_exists :occurred_at, :utc_datetime_usec, null: false
    end

    for column <- ~w(event_payload message_identity version) do
      execute("ALTER TABLE #{prefix}.#{@table} DROP COLUMN IF EXISTS #{column}")
    end

    drop_if_exists index(:domain_events, [:stream_name], prefix: prefix)

    create_if_not_exists unique_index(:domain_events, [:stream_name, :event_number],
                           prefix: prefix
                         )

    create_if_not_exists unique_index(:domain_events, [:event_id], prefix: prefix)
    create_if_not_exists index(:domain_events, [:tenant_id, :occurred_at], prefix: prefix)
  end

  defp change(1, :down, prefix) do
    drop_if_exists table(:domain_events, prefix: prefix)
  end

  # Version 2: module names without the `Elixir.` prefix.

  defp change(2, :up, prefix) do
    execute("""
    UPDATE #{prefix}.#{@table}
       SET stream_name = regexp_replace(stream_name, '^Elixir\\.', ''),
           event_type = regexp_replace(event_type, '^Elixir\\.', '')
    """)
  end

  defp change(2, :down, prefix) do
    prepend = &"CASE WHEN (#{&1}) LIKE 'Elixir.%' THEN (#{&1}) ELSE 'Elixir.' || (#{&1}) END"

    execute("""
    UPDATE #{prefix}.#{@table}
       SET stream_name = #{prepend.("stream_name")}, event_type = #{prepend.("event_type")}
    """)
  end

  # Version 4: the tenant partition spelled `tenant:<id>`.

  defp change(4, :up, prefix) do
    execute(
      "UPDATE #{prefix}.#{@table} SET stream_name = #{Events.respell_partition("stream_name", "id", "tenant")}"
    )
  end

  defp change(4, :down, prefix) do
    execute(
      "UPDATE #{prefix}.#{@table} SET stream_name = #{Events.respell_partition("stream_name", "tenant", "id")}"
    )
  end

  # Version 3: declared names replace the modules' names.

  defp change(3, :up, prefix, opts), do: respell(prefix, renames(opts))
  defp change(3, :down, prefix, opts), do: respell(prefix, Events.invert(renames(opts)))

  defp change(version, direction, prefix, _opts), do: change(version, direction, prefix)

  defp renames(opts), do: Keyword.get_lazy(opts, :renames, &Names.renames/0)

  defp respell(prefix, %{streams: streams, events: events}) do
    for {old, new} <- streams do
      repo().query!(
        "UPDATE #{prefix}.#{@table} SET stream_name = #{Events.rename_stream("stream_name")}" <>
          " WHERE #{Events.heads_stream("stream_name")}",
        [old, new],
        log: false
      )
    end

    for {old, new} <- events do
      repo().query!(
        "UPDATE #{prefix}.#{@table} SET event_type = $2 WHERE event_type = $1",
        [old, new],
        log: false
      )
    end

    :ok
  end
end
