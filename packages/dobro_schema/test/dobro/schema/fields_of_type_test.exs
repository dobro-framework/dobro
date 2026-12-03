defmodule Dobro.Schema.FieldsOfTypeTest do
  use ExUnit.Case, async: true

  defmodule Line do
    use Dobro.Schema

    schema do
      field :value, :integer
    end
  end

  defmodule Order do
    use Dobro.Schema

    schema do
      field :first, Line
      field :name, :string
      field :rest, list_of(Line)
      field :required, non_null(Line)
      field :nested, list_of(non_null(Line))
    end
  end

  test "lists the fields holding a type, or a list or non-null of it, in declaration order" do
    assert Dobro.Schema.fields_of_type(Order, Line) == [:first, :rest, :required, :nested]
  end

  test "is empty when no field holds it" do
    assert Dobro.Schema.fields_of_type(Line, Order) == []
  end
end
