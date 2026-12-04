defmodule Dobro.Domain.ValueObject.BlankAsNilTest do
  use ExUnit.Case, async: true

  # A reminder a form always posts, filled in or not.
  defmodule Reminder do
    use Dobro.Domain.ValueObject, blank_as_nil: true

    schema do
      field :description, :string, required: true, trim: true
      field :due_on, :date
      field :tags, list_of(:string)
      field :label, :string, computed: :compute_label
    end

    def compute_label(%{description: description}), do: description
  end

  defmodule Window do
    use Dobro.Domain.ValueObject, blank_as_nil: true

    schema do
      field :reminder, Reminder
      field :note, :string
    end
  end

  defmodule Plain do
    use Dobro.Domain.ValueObject

    schema do
      field :description, :string
    end
  end

  defmodule Contracts do
    use Dobro.Contract

    defcontract Holder do
      field(:reminder, Reminder)
    end
  end

  test "a value with every field blank is no value, its required fields unchecked" do
    assert {:ok, nil} = Reminder.new(%{})
    assert {:ok, nil} = Reminder.new(%{description: nil, due_on: nil, tags: []})
    assert {:ok, nil} = Reminder.new(%{"description" => "   ", "due_on" => ""})
    assert {:ok, nil} = Reminder.new(%Reminder{})
  end

  test "a value with any field set is built and validated as usual" do
    assert {:ok, %Reminder{description: "Call", label: "Call"}} =
             Reminder.new(%{description: " Call "})

    assert {:error, errors} = Reminder.new(%{due_on: ~D[2026-12-04]})
    assert Enum.any?(errors, &(&1.reason == :required))
  end

  test "a nested blank value object is blank, so its holder is too" do
    assert {:ok, nil} = Window.new(%{reminder: %{description: ""}, note: nil})

    assert {:ok, %Window{reminder: nil, note: "Later"}} =
             Window.new(%{reminder: %{description: ""}, note: "Later"})
  end

  test "a contract field set to a blank value holds nothing" do
    assert {:ok, %{reminder: nil}} = Contracts.Holder.new(%{reminder: %{description: ""}})
  end

  test "without the option, a blank value is still a value" do
    assert {:ok, %Plain{description: nil}} = Plain.new(%{description: ""})
  end
end
