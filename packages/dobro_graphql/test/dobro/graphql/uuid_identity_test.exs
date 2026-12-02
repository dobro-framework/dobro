defmodule Dobro.Graphql.UuidIdentityTest do
  use ExUnit.Case, async: true

  # A create command's identity: a `:uuid` the server generates when the
  # input leaves it out, beside a `:uuid` the input must send.
  defmodule Ids do
    def next, do: "0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b"
  end

  defmodule Thing do
    use Dobro.Schema

    schema do
      field(:id, :uuid, required: true, generate: {Dobro.Graphql.UuidIdentityTest.Ids, :next})
      field(:owner_id, :uuid, required: true)
    end
  end

  defmodule SharedTypes do
    use Dobro.Graphql.Schema, types: [Dobro.Graphql.UuidIdentityTest.Thing]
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

  test "a :uuid field is a GraphQL ID" do
    assert %Absinthe.Type.Object{
             fields: %{owner_id: %{type: %Absinthe.Type.NonNull{of_type: :id}}}
           } =
             Schema.__absinthe_type__(:thing)
  end

  test "a generated field is optional as an input, since the server fills it" do
    assert %Absinthe.Type.InputObject{fields: %{id: %{type: :id}}} =
             Schema.__absinthe_type__(:thing_input)
  end

  test "a required field without generate: stays required as an input" do
    assert %Absinthe.Type.InputObject{
             fields: %{owner_id: %{type: %Absinthe.Type.NonNull{of_type: :id}}}
           } = Schema.__absinthe_type__(:thing_input)
  end

  test "a generated field is still non-null in a result, which always has it" do
    assert %Absinthe.Type.Object{fields: %{id: %{type: %Absinthe.Type.NonNull{of_type: :id}}}} =
             Schema.__absinthe_type__(:thing)
  end
end
