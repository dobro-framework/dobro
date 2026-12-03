defmodule Dobro.Graphql.OneOfInterfaceTest do
  use ExUnit.Case, async: true

  import Dobro.Schema.OneOf, only: [defoneof: 3]

  defmodule Line do
    use Dobro.Schema

    schema do
      field(:id, :uuid, required: true)
      field(:value, :integer)
    end
  end

  defoneof Provision, types: [Coffin, Flowers] do
    shared do
      field(:id, :uuid, required: true)
      field(:kind, :string)
      field(:lines, list_of(non_null(Dobro.Graphql.OneOfInterfaceTest.Line)))
    end

    # Its members are declared after it, so the block names them in full.
    alias Dobro.Graphql.OneOfInterfaceTest.{Coffin, Flowers}

    def discr(%{kind: "coffin"}), do: Coffin
    def discr(%{kind: "flowers"}), do: Flowers
    def discr(_), do: nil
  end

  defmodule Coffin do
    use Dobro.Schema

    schema implements: Provision do
      field(:size, :integer)
    end
  end

  defmodule Flowers do
    use Dobro.Schema

    schema implements: Provision do
      field(:family_only, :boolean)
    end
  end

  defmodule Inputs.Coffin do
    use Dobro.Schema

    schema do
      field(:size, :integer)
    end
  end

  defmodule Inputs.Flowers do
    use Dobro.Schema

    schema do
      field(:family_only, :boolean)
    end
  end

  defoneof Inputs.Provision, types: [Inputs.Coffin, Inputs.Flowers] do
    def discr(_), do: nil
  end

  defmodule Types do
    use Dobro.Graphql.Schema,
      types: [
        {Dobro.Graphql.OneOfInterfaceTest.Provision, :result},
        {Dobro.Graphql.OneOfInterfaceTest.Inputs.Provision, :input}
      ]
  end

  defmodule Schema do
    use Absinthe.Schema
    use Dobro.Graphql.Schema.Root, modules: [Types]

    query do
      field :provisions, list_of(:provision) do
        resolve(fn _, _ ->
          {:ok,
           [
             %{id: "a", kind: "coffin", size: 3, lines: [%{id: "l1", value: 10}]},
             %{id: "b", kind: "flowers", family_only: true, lines: []}
           ]}
        end)
      end
    end
  end

  test "a result oneof with shared fields is an interface of those fields" do
    assert %Absinthe.Type.Interface{fields: fields} = Schema.__absinthe_type__(:provision)
    assert fields |> Map.keys() |> Enum.sort() == [:__typename, :id, :kind, :lines]
  end

  test "its members implement it" do
    assert %Absinthe.Type.Object{interfaces: [:provision]} = Schema.__absinthe_type__(:coffin)
    assert %Absinthe.Type.Object{interfaces: [:provision]} = Schema.__absinthe_type__(:flowers)
  end

  test "its input stays a keyed @oneOf" do
    assert %Absinthe.Type.InputObject{fields: fields} =
             Schema.__absinthe_type__(:provision_input)

    assert Map.has_key?(fields, :coffin)
    assert Map.has_key?(fields, :flowers)
  end

  test "a query reads the shared fields, and each member's own by fragment" do
    query = """
    {
      provisions {
        __typename
        id
        lines { id value }
        ... on Coffin { size }
        ... on Flowers { familyOnly }
      }
    }
    """

    assert {:ok, %{data: %{"provisions" => [coffin, flowers]}}} = Absinthe.run(query, Schema)

    assert coffin == %{
             "__typename" => "Coffin",
             "id" => "a",
             "lines" => [%{"id" => "l1", "value" => 10}],
             "size" => 3
           }

    assert flowers == %{
             "__typename" => "Flowers",
             "id" => "b",
             "lines" => [],
             "familyOnly" => true
           }
  end
end
