defmodule Dobro.Domain.AggregateStateExtendsTest do
  use ExUnit.Case, async: true

  defmodule Sample do
    use Dobro.Domain.Aggregate, stream: "aggregate_state_extends.sample"

    defschema Fields do
      field :name, :string, required: true
      field :enabled, :boolean, default: true
    end

    state extends: Fields do
      field :note, :string
      field :tags, list_of(:string), default: []
    end
  end

  defmodule ExtendsOnly do
    use Dobro.Domain.Aggregate, stream: "aggregate_state_extends.extends_only"

    defschema Fields do
      field :name, :string, required: true
    end

    state extends: Fields
  end

  defmodule Configured do
    use Dobro.Domain.Aggregate, stream: "aggregate_state_extends.configured"

    defschema Fields do
      field :name, :string, trim: true
    end

    state extends: Fields do
      configure :name, required: true
    end
  end

  test "state configures a field it inherits" do
    {:string, opts} = Configured.__schema__(:name)
    assert opts[:required] == true
    assert opts[:trim] == true
  end

  test "state inherits schema fields after version and before local fields" do
    fields = Sample.__fields__()

    assert :version in fields
    assert :id in fields
    assert :name in fields
    assert :enabled in fields
    assert :note in fields

    assert Enum.find_index(Enum.reverse(fields), &(&1 == :version)) <
             Enum.find_index(Enum.reverse(fields), &(&1 == :id))

    assert Enum.find_index(Enum.reverse(fields), &(&1 == :id)) <
             Enum.find_index(Enum.reverse(fields), &(&1 == :name))

    assert Enum.find_index(Enum.reverse(fields), &(&1 == :name)) <
             Enum.find_index(Enum.reverse(fields), &(&1 == :note))
  end

  test "state extends: Parent without a do block injects version and identity" do
    fields = ExtendsOnly.__fields__()

    assert :version in fields
    assert :id in fields
    assert :name in fields
    assert ExtendsOnly.__identity_fields__() == [:id]
  end

  test "a new aggregate starts from its state's defaults" do
    assert %Sample{enabled: true, tags: []} = %Sample{}

    # A new aggregate's pipeline (from input alone) starts from them.
    assert %Sample{enabled: true, tags: []} = Sample.pipeline(%{name: "a"}).state.value
  end
end
