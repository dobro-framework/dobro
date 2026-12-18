defmodule Dobro.App.EventStoreAggregateStreamTest do
  # The stream of an aggregate instance comes from its identity fields, the
  # same way for a stateful aggregate that journals and an event-sourced one.
  use ExUnit.Case, async: true

  alias Dobro.App.Auth.{GlobalContext, TenantContext}
  alias Dobro.App.EventStore

  defmodule ById do
    use Dobro.Domain.Aggregate, stream: "event_store_aggregate_stream.by_id"

    state do
      field :name, :string
    end
  end

  defmodule ByCase do
    use Dobro.Domain.Aggregate,
      stream: "event_store_aggregate_stream.by_case",
      persistence_strategy: :stateful,
      event_store: true

    identity do
      field :case_id, :id
    end

    state do
      field :name, :string
    end
  end

  defmodule ByTwo do
    use Dobro.Domain.Aggregate, stream: "event_store_aggregate_stream.by_two"

    identity do
      field :case_id, :id
      field :kind, :string
    end

    state do
      field :name, :string
    end
  end

  @tenant TenantContext.new(id: 61, identifier: "acme")

  describe "aggregate_stream_id/2" do
    test "an id-keyed aggregate streams by its id" do
      assert EventStore.aggregate_stream_id(%ById{id: 5, version: 1}, @tenant) ==
               "#{ById.__stream_name__()}/tenant:61/id:5"
    end

    test "a case-keyed aggregate streams by its case id, not a missing :id" do
      assert EventStore.aggregate_stream_id(%ByCase{case_id: 7, version: 1}, @tenant) ==
               "#{ByCase.__stream_name__()}/tenant:61/case_id:7"
    end

    test "a two-field identity streams by both, in field order" do
      assert EventStore.aggregate_stream_id(
               %ByTwo{case_id: 7, kind: "music", version: 1},
               GlobalContext.new()
             ) ==
               "#{ByTwo.__stream_name__()}/global/case_id:7:kind:music"
    end

    test "equals the stream a load names from the identity map" do
      assert EventStore.aggregate_stream_id(%ByCase{case_id: 7, version: 2}, @tenant) ==
               EventStore.stream_id(ByCase, @tenant, %{case_id: 7})
    end
  end

  describe "stream_id/3 with a scalar identity" do
    test "names the aggregate's single identity field" do
      assert EventStore.stream_id(ByCase, @tenant, 7) ==
               EventStore.stream_id(ByCase, @tenant, %{case_id: 7})

      assert EventStore.stream_id(ById, @tenant, 5) ==
               EventStore.stream_id(ById, @tenant, %{id: 5})
    end
  end

  describe "the aggregate's declarations" do
    test "are read by the strategy resolver, and absent when not declared" do
      assert ByCase.__persistence_strategy__() == :stateful
      assert ByCase.__event_store__() == true
      assert ById.__persistence_strategy__() == nil
      assert ById.__event_store__() == nil
    end
  end
end
