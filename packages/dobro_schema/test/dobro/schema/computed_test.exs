defmodule Dobro.Schema.ComputedTest do
  use ExUnit.Case, async: true

  alias Dobro.Contract.Helpers

  defmodule Line do
    use Dobro.Schema

    schema do
      field :quantity, :integer, required: true
      field :value, :integer, required: true
      field :total, :integer, computed: :compute_total, validate: [{:max, 1000}]
    end

    def compute_total(%{quantity: quantity, value: value}), do: quantity * value

    def new(value), do: Helpers.new(__MODULE__, value)
    def load(value), do: Helpers.load(__MODULE__, value)
  end

  defmodule Totals do
    def doubled(%{value: value}, factor), do: value * factor
  end

  defmodule Remote do
    use Dobro.Schema

    schema do
      field :value, :integer
      field :doubled, :integer, computed: {Totals, :doubled, [2]}
    end

    def new(value), do: Helpers.new(__MODULE__, value)
  end

  defmodule ExtendedLine do
    use Dobro.Schema

    schema extends: Dobro.Schema.ComputedTest.Line do
      field :note, :string
    end

    def compute_total(%{quantity: quantity, value: value}), do: quantity * value + 1

    def new(value), do: Helpers.new(__MODULE__, value)
  end

  test "is derived from the cast values" do
    assert {:ok, %{total: 6}} = Line.new(%{quantity: 2, value: 3})
  end

  test "ignores a value sent in the input" do
    assert {:ok, %{total: 6}} = Line.new(%{quantity: 2, value: 3, total: 999})
  end

  test "is validated like any other field" do
    assert {:error, errors} = Line.new(%{quantity: 100, value: 100})
    assert Enum.any?(errors, &(&1.path == :total and &1.reason == :too_large))
  end

  test "is skipped when other fields fail, leaving their errors" do
    assert {:error, errors} = Line.new(%{quantity: 2})
    assert Enum.any?(errors, &(&1.path == :value and &1.reason == :required))
    refute Enum.any?(errors, &(&1.path == :total))
  end

  test "load trusts the stored value" do
    assert {:ok, %{total: 7}} = Line.load(%{quantity: 2, value: 3, total: 7})
  end

  test "{Module, :name, args} delegates to another module" do
    assert {:ok, %{doubled: 10}} = Remote.new(%{value: 5})
  end

  test "survives extends:, and a bare name resolves in the extending module" do
    assert {:ok, %{total: 7}} = ExtendedLine.new(%{quantity: 2, value: 3})
  end
end
