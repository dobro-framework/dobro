defmodule Dobro.Domain.ValueObject.ComputedAndPrepareTest do
  use ExUnit.Case, async: true

  # A value object with a derived field, and a parent that sets a field of the
  # value objects it holds.
  defmodule Line do
    use Dobro.Domain.ValueObject

    schema do
      field :description, :string, required: true
      field :quantity, :decimal, default: Decimal.new(1)
      field :value, :decimal, required: true
      field :total, :decimal, computed: :compute_total
      field :category, :string, required: true
    end

    def compute_total(%{quantity: quantity, value: value}),
      do: quantity |> Decimal.mult(value) |> Decimal.round(2)

    def in_category(child, _parent, category), do: Map.put(child, :category, category)

    definvariant total_within_limit(%{total: total}) do
      if Decimal.compare(total, 1000) == :gt, do: {:error, :total_too_large}, else: :ok
    end
  end

  defmodule Coffin do
    use Dobro.Domain.ValueObject

    schema do
      field :coffin, Line, prepare: {Line, :in_category, ["arrangements/coffin"]}
      field :accessories, list_of(Line), prepare: {Line, :in_category, ["arrangements/coffin"]}
    end
  end

  defp reasons({:error, errors}), do: errors |> List.wrap() |> Enum.map(& &1.reason)

  test "a computed field is derived on new, whatever the input sent" do
    assert {:ok, %Line{total: total}} =
             Line.new(%{
               description: "Oak",
               quantity: 2,
               value: "10.505",
               total: "1",
               category: "x"
             })

    assert Decimal.equal?(total, Decimal.new("21.01"))
  end

  test "invariants see the computed value" do
    assert :total_too_large in reasons(
             Line.new(%{description: "Oak", quantity: 2, value: 600, category: "x"})
           )
  end

  test "load trusts the stored total" do
    assert {:ok, %Line{total: "5"}} = Line.load(%{description: "Oak", value: "1", total: "5"})
  end

  test "a parent stamps its children's category, overwriting the client's" do
    assert {:ok, %Coffin{coffin: coffin, accessories: [handles]}} =
             Coffin.new(%{
               "coffin" => %{"description" => "Oak", "value" => "500", "category" => "spoofed"},
               "accessories" => [%{"description" => "Handles", "value" => "40"}]
             })

    assert coffin.category == "arrangements/coffin"
    assert handles.category == "arrangements/coffin"
    assert Decimal.equal?(handles.total, Decimal.new("40"))
  end

  test "a value copied from another record is prepared again" do
    {:ok, line} = Line.new(%{description: "Oak", value: 500, category: "elsewhere"})

    assert {:ok, %Coffin{coffin: %Line{category: "arrangements/coffin"}}} =
             Coffin.new(%{coffin: line})
  end
end
