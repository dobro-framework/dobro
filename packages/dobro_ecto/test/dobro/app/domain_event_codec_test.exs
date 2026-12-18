defmodule Dobro.App.DomainEventCodecTest do
  use ExUnit.Case, async: true

  alias Dobro.App.DomainEventCodec
  alias Dobro.Domain.Messages.Actor
  alias Dobro.Domain.Messages.EventMetadata
  alias Dobro.TestSupport.SampleContact
  alias Dobro.TestSupport.SampleEvent
  alias Dobro.TestSupport.SampleTypedEvents.{ContactUpdated, StatusTransitioned}

  @at ~U[2026-01-02 03:04:05.123456Z]

  defp metadata do
    EventMetadata.new!(%{
      correlation_id: "corr-1",
      causation_id: "cmd-1",
      tenant_id: 9,
      actor: %{type: "user", id: 5, name: "Ada"},
      occurred_at: @at
    })
  end

  test "encodes the event as its type, id, version, metadata and payload" do
    event = %SampleEvent{
      id: "evt-1",
      version: 1,
      metadata: metadata(),
      payload: %{name: "Office Supplies"}
    }

    assert DomainEventCodec.encode(event) == %{
             "event_type" => "Dobro.TestSupport.SampleEvent",
             "id" => "evt-1",
             "version" => 1,
             "metadata" => %{
               correlation_id: "corr-1",
               causation_id: "cmd-1",
               tenant_id: 9,
               actor: %{type: "user", id: 5, name: "Ada"},
               occurred_at: @at
             },
             "payload" => %{name: "Office Supplies"}
           }
  end

  defmodule Named do
    use Dobro.Domain.EventDefinition, namespace: "codec_test"

    defevent ThingHappened do
      payload do
        field :name, :string
      end
    end
  end

  defmodule Credentials do
    use Dobro.Domain.EventDefinition, namespace: "codec_test"

    alias Dobro.Domain.Secret

    defcontract Device do
      field :name, :string
      field :token, Secret
    end

    defevent PasswordChanged do
      payload do
        field :id, :id
        field :encrypted_password, Secret
        field :changed_at, :datetime
        field :devices, list_of(Device)
      end
    end
  end

  describe "a secret in a payload" do
    defp password_changed do
      {:ok, event} =
        Credentials.PasswordChanged.new(%{
          payload: %{
            id: 7,
            encrypted_password: "$2b$hash",
            changed_at: @at,
            devices: [%{name: "Phone", token: "tok-1"}]
          }
        })

      event
    end

    test "is held as a Secret, which does not print" do
      %{payload: payload} = password_changed()

      assert %Dobro.Domain.Secret{} = payload.encrypted_password
      assert Dobro.Domain.Secret.value(payload.encrypted_password) == "$2b$hash"
      refute inspect(payload) =~ "$2b$hash"
      refute inspect(payload) =~ "tok-1"
    end

    test "is encoded whole for delivery and as nil for the journal, at any depth" do
      event = password_changed()

      assert DomainEventCodec.encode(event)["payload"] == %{
               id: 7,
               encrypted_password: "$2b$hash",
               changed_at: @at,
               devices: [%{name: "Phone", token: "tok-1"}]
             }

      journaled = DomainEventCodec.encode_for_journal(event)

      assert journaled["payload"] == %{
               id: 7,
               encrypted_password: nil,
               changed_at: @at,
               devices: [%{name: "Phone", token: nil}]
             }

      assert Map.delete(journaled, "payload") ==
               Map.delete(DomainEventCodec.encode(event), "payload")
    end

    test "makes the event not journaled whole, unless it has no value" do
      refute DomainEventCodec.journaled_whole?(password_changed())

      {:ok, without} = Credentials.PasswordChanged.new(%{payload: %{id: 7, changed_at: @at}})
      assert DomainEventCodec.journaled_whole?(without)

      {:ok, named} = Named.ThingHappened.new(%{payload: %{name: "Lamp"}})
      assert DomainEventCodec.journaled_whole?(named)
      assert DomainEventCodec.encode_for_journal(named) == DomainEventCodec.encode(named)
    end

    test "decodes as nil from a journaled row, and whole from a delivered one" do
      event = password_changed()
      round_trip = fn encoded -> encoded |> Jason.encode!() |> Jason.decode!() end

      assert %Credentials.PasswordChanged{payload: journaled} =
               event
               |> DomainEventCodec.encode_for_journal()
               |> round_trip.()
               |> DomainEventCodec.decode()

      assert journaled.id == 7
      assert journaled.encrypted_password == nil
      assert [%{name: "Phone", token: nil}] = journaled.devices

      assert %Credentials.PasswordChanged{payload: delivered} =
               event |> DomainEventCodec.encode() |> round_trip.() |> DomainEventCodec.decode()

      assert Dobro.Domain.Secret.value(delivered.encrypted_password) == "$2b$hash"
      assert [%{token: token}] = delivered.devices
      assert Dobro.Domain.Secret.value(token) == "tok-1"
    end
  end

  test "a declared name is the event type, and decodes to its module" do
    {:ok, event} = Named.ThingHappened.new(%{payload: %{name: "Lamp"}})

    encoded = DomainEventCodec.encode(event)
    assert encoded["event_type"] == "codec_test.thing_happened"

    decoded = DomainEventCodec.decode(encoded)
    assert decoded.__struct__ == Named.ThingHappened
    assert decoded.payload.name == "Lamp"
  end

  test "round-trips a domain event through encode/decode" do
    event = %SampleEvent{
      id: "evt-1",
      version: 1,
      metadata: metadata(),
      payload: %{name: "Office Supplies"}
    }

    decoded = event |> DomainEventCodec.encode() |> DomainEventCodec.decode()

    assert decoded.__struct__ == SampleEvent
    assert decoded.id == "evt-1"
    assert decoded.version == 1
    assert decoded.payload.name == "Office Supplies"
    assert decoded.metadata == metadata()
  end

  test "decodes metadata from a JSON round-trip, with its actor and time typed" do
    event = %SampleEvent{id: "evt-1", version: 1, metadata: metadata(), payload: %{}}

    decoded =
      event
      |> DomainEventCodec.encode()
      |> Jason.encode!()
      |> Jason.decode!()
      |> DomainEventCodec.decode()

    assert %EventMetadata{
             correlation_id: "corr-1",
             causation_id: "cmd-1",
             tenant_id: 9,
             actor: %Actor{type: "user", id: 5, name: "Ada"},
             occurred_at: @at
           } = decoded.metadata
  end

  test "encode deep-flattens nested value objects in the payload" do
    contact = SampleContact.load!(%{person_id: 7, relationship: "spouse"})

    event = %SampleEvent{
      id: "evt-2",
      version: 1,
      payload: %{name: "Nested", contact: contact, contacts: [contact]}
    }

    encoded = DomainEventCodec.encode(event)

    assert encoded["payload"] == %{
             name: "Nested",
             contact: %{person_id: 7, relationship: "spouse"},
             contacts: [%{person_id: 7, relationship: "spouse"}]
           }

    refute match?(%{__struct__: _}, encoded["payload"].contact)
  end

  test "decode rehydrates nested value objects from a typed event payload" do
    {:ok, event} =
      ContactUpdated.new(%{
        payload: %{
          name: "Alex",
          contact: %{person_id: 3, relationship: "nok"},
          contacts: [%{person_id: 4, relationship: "friend"}]
        }
      })

    encoded = DomainEventCodec.encode(event)
    # Simulate JSONB string-key round-trip
    encoded =
      encoded
      |> Jason.encode!()
      |> Jason.decode!()

    decoded = DomainEventCodec.decode(encoded)

    assert %ContactUpdated{} = decoded
    assert decoded.id == event.id
    assert %ContactUpdated.Payload{} = decoded.payload
    assert decoded.payload.name == "Alex"
    assert %SampleContact{person_id: 3, relationship: "nok"} = decoded.payload.contact

    assert [%SampleContact{person_id: 4, relationship: "friend"}] =
             decoded.payload.contacts
  end

  test "decode keeps plain maps when the event has no payload schema" do
    encoded = %{
      "event_type" => "Dobro.TestSupport.SampleEvent",
      "id" => "msg-3",
      "version" => 2,
      "metadata" => nil,
      "payload" => %{"name" => "Legacy"}
    }

    decoded = DomainEventCodec.decode(encoded)

    assert decoded.payload == %{name: "Legacy"}
    assert decoded.id == "msg-3"
    assert decoded.metadata == nil
  end

  # Rows written before version 4 spell the module as its atom's text.
  test "a row written before the envelope decodes with nil metadata, its Elixir. prefix accepted" do
    encoded = %{
      "event_type" => "Elixir.Dobro.TestSupport.SampleEvent",
      "payload" => %{"name" => "Old"},
      "message_identity" => %{"id" => "msg-old"},
      "version" => 1
    }

    decoded = DomainEventCodec.decode(encoded)

    assert decoded.payload == %{name: "Old"}
    assert decoded.id == nil
    assert decoded.metadata == nil
  end

  test "decode rehydrates nested inline Original contracts in the payload" do
    {:ok, event} =
      StatusTransitioned.new(%{
        payload: %{
          id: 15,
          lifecycle_status: "active",
          occurred_at: ~U[2026-11-05 10:46:01Z],
          original: %{lifecycle_status: "open"}
        }
      })

    encoded =
      event
      |> DomainEventCodec.encode()
      |> Jason.encode!()
      |> Jason.decode!()

    decoded = DomainEventCodec.decode(encoded)

    assert %StatusTransitioned{} = decoded
    assert %StatusTransitioned.Payload{} = decoded.payload
    assert decoded.payload.lifecycle_status == "active"

    assert %StatusTransitioned.Payload.Original{lifecycle_status: "open"} =
             decoded.payload.original
  end
end
