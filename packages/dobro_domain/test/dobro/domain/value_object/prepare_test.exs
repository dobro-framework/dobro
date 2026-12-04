defmodule Dobro.Domain.ValueObject.PrepareTest do
  use ExUnit.Case, async: true

  # Who a plan covers: the purchaser, unless it is for someone else.
  defmodule Coverage do
    use Dobro.Domain.ValueObject, prepare: :cover_purchaser

    schema do
      field :plan_for, :string, default: "purchaser"
      field :purchaser_id, :id, required: true
      field :covered_id, :id
      field :relationship, :string
    end

    def cover_purchaser(input) do
      if Map.get(input, :plan_for) in [nil, "purchaser"] do
        Map.merge(input, %{covered_id: Map.get(input, :purchaser_id), relationship: nil})
      else
        input
      end
    end
  end

  # Filled in only when something else was.
  defmodule Reminder do
    use Dobro.Domain.ValueObject, blank_as_nil: true, prepare: {__MODULE__, :stamp}

    schema do
      field :description, :string
      field :source, :string
    end

    def stamp(input), do: Map.put(input, :source, "form")
  end

  defmodule Contracts do
    use Dobro.Contract

    defcontract Holder do
      field(:coverage, Coverage)
    end
  end

  test "shapes the value object's own input before it is cast" do
    assert {:ok, %Coverage{covered_id: 7, relationship: nil}} =
             Coverage.new(%{purchaser_id: 7, covered_id: 9, relationship: "Son"})

    assert {:ok, %Coverage{covered_id: 9, relationship: "Son"}} =
             Coverage.new(%{
               plan_for: "someone_else",
               purchaser_id: 7,
               covered_id: 9,
               relationship: "Son"
             })
  end

  test "reads string keys as the fields" do
    assert {:ok, %Coverage{covered_id: 7}} = Coverage.new(%{"purchaser_id" => 7})
  end

  test "a contract's value object field is prepared" do
    assert {:ok, %{coverage: %Coverage{covered_id: 7}}} =
             Contracts.Holder.new(%{coverage: %{purchaser_id: 7, covered_id: 9}})
  end

  test "a stored value is loaded as it is" do
    assert {:ok, %Coverage{covered_id: 9}} = Coverage.load(%{purchaser_id: 7, covered_id: 9})
  end

  test "a blank value is no value, never prepared into one" do
    assert {:ok, nil} = Reminder.new(%{description: ""})
    assert {:ok, %Reminder{source: "form"}} = Reminder.new(%{description: "Call"})
  end

  test "a reference that names no function is refused when the value object compiles" do
    assert_raise ArgumentError, ~r/prepare: on a value object/, fn ->
      defmodule Broken do
        use Dobro.Domain.ValueObject, prepare: "cover"
      end
    end
  end
end
