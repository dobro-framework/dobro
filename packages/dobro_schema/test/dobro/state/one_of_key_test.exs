defmodule Dobro.State.OneOfKeyTest do
  use ExUnit.Case, async: true

  # Neither member's value says which it is: discr/1 can only tell them apart
  # by a `kind` that a load or an event carries.
  defmodule Circle do
    use Dobro.Schema

    schema do
      field :kind, :string, default: "circle"
      field :size, :integer, required: true
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  defmodule Square do
    use Dobro.Schema

    schema do
      field :kind, :string, default: "square"
      field :size, :integer, required: true
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  defmodule Shape do
    use Dobro.Schema.OneOf,
      types: [Circle, Square],
      discr: &__MODULE__.discr/1

    def discr(%{kind: "square"}), do: Square
    def discr(%{"kind" => "square"}), do: Square
    def discr(%{kind: "circle"}), do: Circle
    def discr(%{"kind" => "circle"}), do: Circle
    def discr(_), do: nil
  end

  # An input twin of `Square`: same leaf name, so the same key.
  defmodule Inputs.Square do
    use Dobro.Schema

    schema do
      field :size, :integer, required: true
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  defmodule Drawing do
    use Dobro.Schema

    schema do
      field :shape, Shape, required: true
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  defmodule Gallery do
    use Dobro.Schema

    schema do
      field :shapes, list_of(non_null(Shape))
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  test "a non-null member of a list is chosen as a nullable one is" do
    assert {:ok, %Gallery{shapes: [%Square{size: 1}, %Circle{size: 2}]}} =
             Gallery.new(%{shapes: [%{square: %{size: 1}}, %{"kind" => "circle", "size" => 2}]})

    assert {:error, errors} = Gallery.new(%{shapes: [nil]})
    assert Enum.any?(List.wrap(errors), &(&1.reason == :required))
  end

  test "a keyed envelope casts its value as the member its key names" do
    assert {:ok, %Drawing{shape: %Square{kind: "square", size: 2}}} =
             Drawing.new(%{shape: %{square: %{size: 2}}})

    assert {:ok, %Drawing{shape: %Circle{kind: "circle", size: 3}}} =
             Drawing.new(%{shape: %{"circle" => %{"size" => 3}}})
  end

  test "an unkeyed value is still cast by discr/1" do
    assert {:ok, %Drawing{shape: %Square{size: 4}}} =
             Drawing.new(%{shape: %{"kind" => "square", "size" => 4}})
  end

  test "a twin oneof's member struct is cast as the member with its key" do
    {:ok, input} = Inputs.Square.new(%{size: 5})

    assert {:ok, %Drawing{shape: %Square{kind: "square", size: 5}}} =
             Drawing.new(%{shape: input})
  end

  test "a keyed member's own errors are reported" do
    assert {:error, errors} = Drawing.new(%{shape: %{square: %{}}})
    assert Enum.any?(List.wrap(errors), &(&1.reason == :required))
  end
end
