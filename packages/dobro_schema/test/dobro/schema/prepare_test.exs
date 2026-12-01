defmodule Dobro.Schema.PrepareTest do
  use ExUnit.Case, async: true

  alias Dobro.Contract.Helpers

  defmodule Amount do
    use Dobro.Schema

    schema do
      field :description, :string
      field :category, :string, required: true
    end

    def in_category(child, _parent, category), do: Map.put(child, :category, category)

    def new(value), do: Helpers.new(__MODULE__, value)
  end

  defmodule Coffin do
    use Dobro.Schema

    schema do
      field :shape, :string
      field :coffin, Amount, prepare: {Amount, :in_category, ["arrangements/coffin"]}
      field :accessories, list_of(Amount), prepare: :accessory
    end

    # Same-module form; it sees the parent's input.
    def accessory(child, parent), do: Map.put(child, :category, "coffin/#{parent.shape}")

    def new(value), do: Helpers.new(__MODULE__, value)
  end

  defmodule Unprepared do
    use Dobro.Schema

    schema do
      field :line, Amount
    end

    def new(value), do: Helpers.new(__MODULE__, value)
  end

  test "sets a child's field before the child is cast" do
    assert {:ok, %{coffin: %Amount{category: "arrangements/coffin"}}} =
             Coffin.new(%{coffin: %{description: "Oak"}})
  end

  test "overwrites what the input sent, whatever its key" do
    assert {:ok, %{coffin: %Amount{category: "arrangements/coffin"}}} =
             Coffin.new(%{coffin: %{"description" => "Oak", "category" => "spoofed"}})
  end

  test "prepares each item of a list, with the parent's input" do
    assert {:ok,
            %{accessories: [%Amount{category: "coffin/oval"}, %Amount{category: "coffin/oval"}]}} =
             Coffin.new(%{
               shape: "oval",
               accessories: [%{description: "Handles"}, %{description: "Lining"}]
             })
  end

  test "prepares a struct again (a value copied from another record)" do
    copied = %Amount{description: "Oak", category: "elsewhere"}

    assert {:ok, %{coffin: %Amount{category: "arrangements/coffin"}}} =
             Coffin.new(%{coffin: copied})
  end

  test "leaves nil alone" do
    assert {:ok, %{coffin: nil}} = Coffin.new(%{coffin: nil})
  end

  test "without prepare:, the child's own required: still applies" do
    assert {:error, errors} = Unprepared.new(%{line: %{description: "Oak"}})
    assert Enum.any?(errors, &(&1.reason == :required))
  end
end
