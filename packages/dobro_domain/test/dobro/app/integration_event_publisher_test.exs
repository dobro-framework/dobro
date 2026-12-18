defmodule Dobro.App.IntegrationEventPublisherTest do
  use ExUnit.Case, async: true

  alias Dobro.Domain.Messages.EventMetadata

  defmodule WidgetCreated do
    defstruct [:id, :version, :metadata, :payload]
  end

  @at ~U[2026-01-02 03:04:05Z]

  defp metadata(overrides \\ %{}) do
    EventMetadata.new!(
      Map.merge(
        %{
          correlation_id: "corr-1",
          causation_id: "cmd-1",
          tenant_id: 1,
          actor: %{type: "user", id: 3, name: "Ada"},
          occurred_at: @at
        },
        overrides
      )
    )
  end

  test "build produces snake_case event_name and BC topic" do
    event = %WidgetCreated{id: "evt-1", metadata: metadata(), payload: %{id: 7}}

    built =
      Dobro.App.IntegrationEventPublisher.build(
        event,
        [stream_name: "Widget", subject_id: :id],
        [topic: "widgets", subject_type: "widget"],
        fn e -> %{id: e.id} end
      )

    assert built.topic == "widgets"
    assert built.event_name == "widget_created"
    assert built.subject_type == "widget"
    assert built.subject_id == 7
    assert built.payload.id == 7
  end

  test "the integration event is identified and caused by the domain event, at its time" do
    event = %WidgetCreated{id: "evt-1", metadata: metadata(), payload: %{id: 7}}

    built =
      Dobro.App.IntegrationEventPublisher.build(
        event,
        [stream_name: "Widget", subject_id: :id],
        [topic: "widgets", subject_type: "widget"],
        fn e -> %{id: e.id} end
      )

    assert built.id == "evt-1"
    assert built.causation_id == "evt-1"
    assert built.correlation_id == built_metadata_correlation(event)
    assert built.occurred_at == @at
  end

  test "the tenant and the actor travel with the payload as plain data" do
    event = %WidgetCreated{id: "evt-1", metadata: metadata(), payload: %{id: 7}}

    built =
      Dobro.App.IntegrationEventPublisher.build(
        event,
        [stream_name: "Widget", subject_id: :id],
        [topic: "widgets", subject_type: "widget"],
        fn e -> %{id: e.id} end
      )

    assert built.payload == %{id: 7, tenant_id: 1, actor: %{type: "user", id: 3, name: "Ada"}}
  end

  test "a transform's own tenant and actor are kept; a global event has no tenant" do
    event = %WidgetCreated{id: "evt-1", metadata: metadata(%{tenant_id: nil}), payload: %{id: 7}}

    built =
      Dobro.App.IntegrationEventPublisher.build(
        event,
        [stream_name: "Widget", subject_id: :id],
        [topic: "widgets", subject_type: "widget"],
        fn _e -> %{actor: %{type: "system"}} end
      )

    assert built.payload == %{tenant_id: nil, actor: %{type: "system"}}
  end

  test "an event without metadata is published without context" do
    event = %WidgetCreated{id: "evt-1", payload: %{id: 7}}

    built =
      Dobro.App.IntegrationEventPublisher.build(
        event,
        [stream_name: "Widget", subject_id: :id],
        [topic: "widgets", subject_type: "widget"],
        fn e -> %{id: e.id} end
      )

    assert built.payload == %{id: 7}
    assert built.occurred_at == nil
  end

  test "name override replaces the default event name" do
    event = %WidgetCreated{id: "evt-2", metadata: metadata(), payload: %{id: 7}}

    built =
      Dobro.App.IntegrationEventPublisher.build(
        event,
        [stream_name: "Widget", subject_id: :id, name: "renamed"],
        [topic: "widgets", subject_type: "widget"],
        fn e -> %{id: e.id} end
      )

    assert built.event_name == "renamed"
  end

  test "enum atoms in the public payload are stored as strings" do
    event = %WidgetCreated{id: "evt-3", metadata: metadata(), payload: %{id: 7}}

    built =
      Dobro.App.IntegrationEventPublisher.build(
        event,
        [stream_name: "Widget", subject_id: :id],
        [topic: "widgets", subject_type: "widget"],
        fn _e ->
          %{
            status: :active,
            next_of_kin_is: nil,
            flagged: true,
            skipped: false,
            tags: [:draft, :open],
            original: %{status: :closed, note: "kept"}
          }
        end
      )

    assert built.payload == %{
             status: "active",
             next_of_kin_is: nil,
             flagged: true,
             skipped: false,
             tags: ["draft", "open"],
             original: %{status: "closed", note: "kept"},
             tenant_id: 1,
             actor: %{type: "user", id: 3, name: "Ada"}
           }
  end

  test "subject_id and subject_type read a path into a field holding a value" do
    event = %WidgetCreated{
      id: "evt-4",
      metadata: metadata(),
      payload: %{subject: %{type: "case", id: "c-1"}, name: "Call"}
    }

    built =
      Dobro.App.IntegrationEventPublisher.build(
        event,
        [stream_name: "Widget", subject_id: [:subject, :id]],
        [topic: "widgets", subject_type: {:field, [:subject, :type]}],
        fn e -> %{name: e.name} end
      )

    assert built.subject_type == "case"
    assert built.subject_id == "c-1"
    assert built.partition_key == "c-1"
  end

  test "a path through a field with no value reads nil" do
    event = %WidgetCreated{id: "evt-5", metadata: metadata(), payload: %{subject: nil}}

    built =
      Dobro.App.IntegrationEventPublisher.build(
        event,
        [stream_name: "Widget", subject_id: [:subject, :id]],
        [topic: "widgets", subject_type: "widget"],
        fn _e -> %{} end
      )

    assert built.subject_id == nil
  end

  defp built_metadata_correlation(%{metadata: %{correlation_id: id}}), do: id
end
