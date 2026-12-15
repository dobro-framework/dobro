defmodule Dobro.App.SelectionTest do
  use ExUnit.Case, async: true

  alias Dobro.App.Selection

  defmodule Kind do
    use Dobro.Enum

    defenum Values do
      value(:create_resource)
      value(:send_notification)
    end
  end

  defmodule MappingField do
    use Dobro.Schema

    schema do
      field(:from, list_of(:string))
      field(:to, :string)
    end
  end

  defmodule Mapping do
    use Dobro.Schema

    schema do
      field(:id, :id)
      field(:name, :string)
      field(:kind, Kind.Values)
      field(:fields, list_of(MappingField))
    end
  end

  # A oneof association: each member's fields are selected by fragment.
  defmodule Line do
    use Dobro.Schema

    schema do
      field(:id, :uuid)
      field(:kind, :string)
    end
  end

  defmodule Coffin do
    use Dobro.Schema

    schema do
      field(:id, :uuid)
      field(:coffin, Line)
    end
  end

  defmodule Flowers do
    use Dobro.Schema

    schema do
      field(:id, :uuid)
      field(:lines, list_of(Line))
    end
  end

  defmodule Provision do
    use Dobro.Schema.OneOf, types: [Coffin, Flowers], discr: &__MODULE__.discr/1
    def discr(_), do: nil
  end

  defmodule Plan do
    use Dobro.Schema

    schema do
      field(:id, :uuid)
      field(:provisions, list_of(Provision))
    end
  end

  test "a oneof association is read by its members' fields together" do
    projected = %{
      id: :leaf,
      provisions: %{id: :leaf, coffin: %{kind: :leaf}, lines: %{id: :leaf}}
    }

    %{associations: %{provisions: provisions}} = Selection.from_projection(projected, Plan)

    assert provisions.fields == MapSet.new([:id])
    assert provisions.associations.coffin.fields == MapSet.new([:kind])
    assert provisions.associations.lines.fields == MapSet.new([:id])
  end

  test "treats list_of(contract) as an association when nested projection is present" do
    projected = %{id: :leaf, fields: %{from: :leaf, to: :leaf}}

    selection = Selection.from_projection(projected, Mapping)

    assert MapSet.member?(selection.fields, :id)
    refute MapSet.member?(selection.fields, :fields)
    assert Map.has_key?(selection.associations, :fields)
    assert MapSet.member?(selection.associations.fields.fields, :from)
    assert MapSet.member?(selection.associations.fields.fields, :to)
  end

  test "keeps list_of(scalar) as a scalar field" do
    projected = %{from: :leaf, to: :leaf}

    selection = Selection.from_projection(projected, MappingField)

    assert MapSet.member?(selection.fields, :from)
    assert MapSet.member?(selection.fields, :to)
    assert selection.associations == %{}
  end

  test "leaf and nested projections both count as selected scalars" do
    projected = %{name: :leaf}

    selection = Selection.from_projection(projected, Mapping)

    assert MapSet.equal?(selection.fields, MapSet.new([:name]))
  end

  test "includes enum fields when selected as leaves" do
    projected = %{id: :leaf, kind: :leaf, name: :leaf}

    selection = Selection.from_projection(projected, Mapping)

    assert MapSet.member?(selection.fields, :kind)
    refute Map.has_key?(selection.associations, :kind)
  end

  defmodule CreateParams do
    use Dobro.Schema

    schema do
      field(:resource, :string)
    end
  end

  defmodule NotifyParams do
    use Dobro.Schema

    schema do
      field(:recipient, :string)
    end
  end

  # Params whose member follows the sibling `kind`.
  defmodule Params do
    use Dobro.Schema.OneOfBy,
      types: [CreateParams, NotifyParams],
      by: :kind,
      resolve: &__MODULE__.resolve/1

    def resolve(:create_resource), do: CreateParams
    def resolve(:send_notification), do: NotifyParams
    def resolve(_), do: nil
  end

  defmodule Step do
    use Dobro.Schema

    schema do
      field(:id, :id)
      field(:name, :string)
      field(:kind, Kind.Values)
      field(:params, Params)
    end
  end

  test "a selected OneOfBy brings the field that chooses its member" do
    projected = %{id: :leaf, params: %{resource: :leaf}}

    selection = Selection.from_projection(projected, Step)

    assert MapSet.member?(selection.fields, :kind)
    assert MapSet.member?(selection.fields, :id)
    refute MapSet.member?(selection.fields, :name)
  end

  test "a OneOfBy is read by its members' fields together" do
    projected = %{params: %{resource: :leaf, recipient: :leaf}}

    %{associations: %{params: params}} = Selection.from_projection(projected, Step)

    assert MapSet.equal?(params.fields, MapSet.new([:resource, :recipient]))
  end

  test "an unselected OneOfBy does not add its controller" do
    selection = Selection.from_projection(%{id: :leaf, name: :leaf}, Step)

    assert MapSet.equal?(selection.fields, MapSet.new([:id, :name]))
  end

  test "new/1 reads fields and associations' fields" do
    selection = Selection.new([:id, :name, tenant: [:id, :identifier]])

    assert MapSet.equal?(selection.fields, MapSet.new([:id, :name]))
    assert MapSet.equal?(selection.associations.tenant.fields, MapSet.new([:id, :identifier]))
  end

  test "selecting/2 sets the selection the next route is called with" do
    context = Dobro.App.ExecutionContext.selecting(%Dobro.App.ExecutionContext{}, [:kind, :name])

    assert MapSet.equal?(context.selection.fields, MapSet.new([:kind, :name]))
  end
end
