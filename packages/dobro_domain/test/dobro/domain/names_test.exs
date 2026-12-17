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

  defmodule NamedThing do
    use Dobro.Domain.Aggregate, stream: "names_test.thing"

    state do
      field :name, :string
    end
  end

  setup do
    Names.reset()
    :ok
  end

  test "an event is named under its module's namespace, or exactly by name:" do
    assert NamedEvents.ThingCreated.__event_name__() == "names_test.thing_created"
    assert NamedEvents.ThingRenamed.__event_name__() == "names_test.thing_given_a_name"
  end

  test "an aggregate's stream is named by stream:" do
    assert NamedThing.__stream_name__() == "names_test.thing"
  end

  test "a stored name finds its module" do
    assert Names.event_module("names_test.thing_created") == {:ok, NamedEvents.ThingCreated}
    assert Names.event_module("names_test.thing_given_a_name") == {:ok, NamedEvents.ThingRenamed}
    assert Names.aggregate_module("names_test.thing") == {:ok, NamedThing}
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

  test "renames pair each declared name with the name its module gave rows before" do
    %{streams: streams, events: events} = Names.renames()

    assert streams["Dobro.Domain.NamesTest.NamedThing_events"] == "names_test.thing"
    assert events["Dobro.Domain.NamesTest.NamedEvents.ThingCreated"] == "names_test.thing_created"

    assert events["Dobro.Domain.NamesTest.NamedEvents.ThingRenamed"] ==
             "names_test.thing_given_a_name"
  end

  test "verify! builds the index of every loaded name" do
    assert Names.verify!() == :ok
  end

  test "an aggregate without a stream name does not compile" do
    assert_raise ArgumentError, ~r/needs stream:/, fn ->
      defmodule Unnamed do
        use Dobro.Domain.Aggregate
      end
    end

    assert_raise ArgumentError, ~r/needs stream:/, fn ->
      defmodule BlankStream do
        use Dobro.Domain.Aggregate, stream: ""
      end
    end
  end

  test "an events module without a namespace does not compile" do
    assert_raise ArgumentError, ~r/needs namespace:/, fn ->
      defmodule UnnamedEvents do
        use Dobro.Domain.EventDefinition
      end
    end

    assert_raise ArgumentError, ~r/needs namespace:/, fn ->
      defmodule BadNamespace do
        use Dobro.Domain.EventDefinition, namespace: :orders
      end
    end
  end

  test "two events of one module with one name do not compile" do
    assert_raise ArgumentError, ~r/already has an event named "names_test.twice"/, fn ->
      defmodule TwiceEvents do
        use Dobro.Domain.EventDefinition, namespace: "names_test"

        defevent Twice do
          payload do
            field :id, :id
          end
        end

        defevent TwiceAgain, name: "names_test.twice" do
          payload do
            field :id, :id
          end
        end
      end
    end
  end
end
