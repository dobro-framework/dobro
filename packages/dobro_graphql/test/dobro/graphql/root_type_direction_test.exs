defmodule Dobro.Graphql.RootTypeDirectionTest do
  use ExUnit.Case, async: true

  # An output contract with a field the server derives, and its input twin
  # without it: they share a name, so each is registered in one direction.
  defmodule Money do
    use Dobro.Schema

    schema do
      field(:value, :decimal)
      field(:total, :decimal)
    end
  end

  defmodule Inputs.Money do
    use Dobro.Schema

    schema do
      field(:value, :decimal)
    end
  end

  defmodule SharedTypes do
    use Dobro.Graphql.Schema,
      types: [
        {Dobro.Graphql.RootTypeDirectionTest.Money, :result},
        {Dobro.Graphql.RootTypeDirectionTest.Inputs.Money, :input}
      ]
  end

  defmodule Schema do
    use Absinthe.Schema
    use Dobro.Graphql.Schema.Root, modules: [SharedTypes]

    query do
      field :health, :string do
        resolve(fn _, _ -> {:ok, "ok"} end)
      end
    end
  end

  test "a {module, :result} root type emits only its object" do
    assert %Absinthe.Type.Object{fields: fields} = Schema.__absinthe_type__(:money)
    assert Map.has_key?(fields, :total)
  end

  test "a {module, :input} root type emits only its input, under the shared name" do
    assert %Absinthe.Type.InputObject{fields: fields} = Schema.__absinthe_type__(:money_input)
    assert Map.has_key?(fields, :value)
    refute Map.has_key?(fields, :total)
  end

  test "a direction other than :result or :input is refused" do
    assert_raise ArgumentError, ~r/must be :result or :input/, fn ->
      defmodule BadDirection do
        use Dobro.Graphql.Schema,
          types: [{Dobro.Graphql.RootTypeDirectionTest.Money, :both}]
      end
    end
  end
end
