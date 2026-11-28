defmodule Dobro.Runtime.Outbox.PostgresTest do
  use ExUnit.Case, async: true

  alias Dobro.Runtime.Outbox.Postgres

  test "cast_occurred_at!/1 keeps DateTime values at usec precision" do
    assert %DateTime{microsecond: {123_456, 6}} =
             Postgres.cast_occurred_at!(~U[2026-11-05 10:30:20.123456Z])
  end

  test "cast_occurred_at!/1 parses ISO8601 strings including truncated Z forms" do
    assert %DateTime{year: 2026, second: 20, microsecond: {0, 6}} =
             Postgres.cast_occurred_at!("2026-11-05T10:30:20Z")
  end

  test "cast_occurred_at!/1 rejects unparseable values" do
    assert_raise ArgumentError, ~r/invalid occurred_at/, fn ->
      Postgres.cast_occurred_at!("not-a-datetime")
    end

    assert_raise ArgumentError, ~r/invalid occurred_at/, fn -> Postgres.cast_occurred_at!(42) end
  end

  test "retention is required" do
    assert_raise ArgumentError, ~r/:retention is required/, fn -> Postgres.validate_opts!([]) end
    assert :ok = Postgres.validate_opts!(retention: 1_000)
  end
end
