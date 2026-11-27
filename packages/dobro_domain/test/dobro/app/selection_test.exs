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
