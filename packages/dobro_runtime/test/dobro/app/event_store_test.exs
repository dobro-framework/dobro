defmodule Dobro.Runtime.EventStoreTest do
  use Dobro.Runtime.EventCase, async: false

  alias Dobro.App.EventStore
  alias Dobro.Domain.Messages.EventMetadata
  alias Dobro.Runtime.TestFixtures.Happened

  @at ~U[2026-01-02 03:04:05.123456Z]

  defp metadata(tenant_id) do
    EventMetadata.new!(%{
      correlation_id: "corr-1",
      causation_id: "cmd-1",
      tenant_id: tenant_id,
      actor: %{type: "user", id: 5, name: "Ada"},
      occurred_at: @at
    })
  end

  defp event(version, tenant_id \\ 9) do
    %{Happened.new(%{name: "n#{version}"}, version) | metadata: metadata(tenant_id)}
  end

  test "append writes one row per event, with the tenant and time promoted, and read reassembles" do
    events = [event(1), event(2)]

    assert {:ok, :ok} =
             TestRepo.transaction(fn -> EventStore.append("S/tenant:9/id:1", events) end)

    assert %{rows: rows} =
             TestRepo.query!("""
             SELECT event_id, event_number, event_type, tenant_id, occurred_at, payload, metadata
               FROM event_store.domain_events ORDER BY event_number
             """)

    assert [
             [
               id_1,
               1,
               "Dobro.Runtime.TestFixtures.Happened",
               9,
               at,
               %{"name" => "n1"},
               meta
             ],
             [_id_2, 2, _, 9, _, %{"name" => "n2"}, _]
           ] = rows

    assert id_1 == hd(events).id
    assert DateTime.from_naive!(at, "Etc/UTC") == @at
    assert meta["causation_id"] == "cmd-1"
    assert meta["actor"] == %{"type" => "user", "id" => 5, "name" => "Ada"}

    assert EventStore.read_stream("S/tenant:9/id:1") == events
  end

  test "a global event has no tenant" do
    assert {:ok, :ok} =
             TestRepo.transaction(fn -> EventStore.append("S/global/id:1", [event(1, nil)]) end)

    assert %{rows: [[nil]]} = TestRepo.query!("SELECT tenant_id FROM event_store.domain_events")
    assert [%Happened{metadata: %{tenant_id: nil}}] = EventStore.read_stream("S/global/id:1")
  end

  test "a second event at the same number is a concurrent modification, and leaves no row" do
    assert {:ok, :ok} =
             TestRepo.transaction(fn -> EventStore.append("S/tenant:9/id:1", [event(1)]) end)

    assert {:error, %Dobro.Error{reason: :concurrent_modification}} =
             TestRepo.transaction(fn ->
               case EventStore.append("S/tenant:9/id:1", [event(1), event(2)]) do
                 {:error, error} -> TestRepo.rollback(error)
                 :ok -> :ok
               end
             end)

    assert %{rows: [[1]]} = TestRepo.query!("SELECT count(*) FROM event_store.domain_events")
  end
end
