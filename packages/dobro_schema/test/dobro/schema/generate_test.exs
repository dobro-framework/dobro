defmodule Dobro.Schema.GenerateTest do
  use ExUnit.Case, async: true

  alias Dobro.Contract.Helpers

  @uuid "0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b"
  @generated "0190a1b2-c3d4-7e5f-8a6b-000000000001"

  defmodule Ids do
    def next, do: "0190a1b2-c3d4-7e5f-8a6b-000000000001"
  end

  defmodule Identity do
    use Dobro.Schema

    schema do
      field :id, :uuid, required: true, generate: {Dobro.Schema.GenerateTest.Ids, :next}
    end

    def new(value), do: Helpers.new(__MODULE__, value)
  end

  defmodule Local do
    use Dobro.Schema

    schema do
      field :id, :uuid, generate: :next_id
    end

    def next_id, do: "0190a1b2-c3d4-7e5f-8a6b-000000000002"

    def new(value), do: Helpers.new(__MODULE__, value)
  end

  test "fills a field the input leaves out, satisfying required" do
    assert {:ok, %{id: @generated}} = Identity.new(%{})
  end

  test "fills a nil or blank value" do
    assert {:ok, %{id: @generated}} = Identity.new(%{id: nil})
    assert {:ok, %{id: @generated}} = Identity.new(%{id: ""})
  end

  test "keeps a value the input sends" do
    assert {:ok, %{id: @uuid}} = Identity.new(%{id: @uuid})
  end

  test "still refuses an invalid value the input sends" do
    assert {:error, errors} = Identity.new(%{id: "12"})
    assert Enum.any?(errors, &(&1.path == :id and &1.reason == :invalid))
  end

  test "names a function in the schema's own module with :name" do
    assert {:ok, %{id: "0190a1b2-c3d4-7e5f-8a6b-000000000002"}} = Local.new(%{})
  end

  test "a malformed reference raises when the schema compiles" do
    assert_raise ArgumentError, ~r/generate: on field :id/, fn ->
      defmodule Malformed do
        use Dobro.Schema

        schema do
          field :id, :uuid, generate: "not a reference"
        end
      end
    end
  end
end
