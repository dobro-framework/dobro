defmodule Dobro.Domain.NamesTest do
  use ExUnit.Case, async: false

  alias Dobro.Domain.Names

  defmodule NamedEvents do
    use Dobro.Domain.EventDefinition, namespace: "names_test"

    defevent ThingCreated do
      payload do
        field :id, :id
      end
    end

    defevent ThingRenamed, name: "names_test.thing_given_a_name" do
      payload do
        field :id, :id
      end
    end
  end

  defmodule UnnamedEvents do
    use Dobro.Domain.EventDefinition

    defevent Happened do
      payload do
        field :id, :id
      end
    end
  end

  defmodule NamedThing do
    use Dobro.Domain.Aggregate, stream: "names_test.thing"

    state do
      field :name, :string
    end
  end

  defmodule UnnamedThing do
    use Dobro.Domain.Aggregate

    state do
      field :name, :string
    end
  end

  setup do
    Names.reset()
    :ok
  end

  test "an event is named under its module's namespace, exactly by name:, or by its module" do
    assert NamedEvents.ThingCreated.__event_name__() == "names_test.thing_created"
    assert NamedEvents.ThingRenamed.__event_name__() == "names_test.thing_given_a_name"

    assert UnnamedEvents.Happened.__event_name__() ==
             "Dobro.Domain.NamesTest.UnnamedEvents.Happened"
  end

  test "an aggregate's stream is named by stream:, or by its module" do
    assert NamedThing.__stream_name__() == "names_test.thing"
    assert UnnamedThing.__stream_name__() == "Dobro.Domain.NamesTest.UnnamedThing_events"
  end

  test "a stored name finds its module, declared or not" do
    assert Names.event_module("names_test.thing_created") == {:ok, NamedEvents.ThingCreated}
    assert Names.event_module("names_test.thing_given_a_name") == {:ok, NamedEvents.ThingRenamed}

    assert Names.event_module("Dobro.Domain.NamesTest.UnnamedEvents.Happened") ==
             {:ok, UnnamedEvents.Happened}

    assert Names.aggregate_module("names_test.thing") == {:ok, NamedThing}

    assert Names.aggregate_module("Dobro.Domain.NamesTest.UnnamedThing_events") ==
             {:ok, UnnamedThing}

    assert Names.event_module("names_test.no_such_thing") == :error
    assert Names.aggregate_module("names_test.nothing") == :error
  end

  test "a module loaded after the index was built is found" do
    assert Names.event_module("names_test.late") == :error

    defmodule LateEvents do
      use Dobro.Domain.EventDefinition, namespace: "names_test"

      defevent Late do
        payload do
          field :id, :id
        end
      end
    end

    assert Names.event_module("names_test.late") == {:ok, LateEvents.Late}
  end

  test "renames pair each declared name with the module-derived one it replaces" do
    %{streams: streams, events: events} = Names.renames()

    assert streams["Dobro.Domain.NamesTest.NamedThing_events"] == "names_test.thing"
    refute Map.has_key?(streams, "Dobro.Domain.NamesTest.UnnamedThing_events")
    assert events["Dobro.Domain.NamesTest.NamedEvents.ThingCreated"] == "names_test.thing_created"

    assert events["Dobro.Domain.NamesTest.NamedEvents.ThingRenamed"] ==
             "names_test.thing_given_a_name"

    refute Map.has_key?(events, "Dobro.Domain.NamesTest.UnnamedEvents.Happened")
  end

  test "a name must be a non-empty string" do
    assert_raise ArgumentError, ~r/stream: must be a name/, fn ->
      defmodule BadStream do
        use Dobro.Domain.Aggregate, stream: ""
      end
    end

    assert_raise ArgumentError, ~r/namespace: must be a name/, fn ->
      defmodule BadNamespace do
        use Dobro.Domain.EventDefinition, namespace: :orders
      end
    end
  end
end
