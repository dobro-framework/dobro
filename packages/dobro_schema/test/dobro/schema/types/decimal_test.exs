defmodule Dobro.Schema.Types.DecimalTest do
  use ExUnit.Case, async: true

  alias Dobro.Schema.Types.Decimal, as: DecimalType

  test "passes through Decimal structs" do
    value = Decimal.new("1000.00")
    assert DecimalType.new(value) == value
  end

  test "parses numeric strings exactly, as JSON and GraphQL send amounts" do
    assert DecimalType.new("1000.00") == Decimal.new("1000.00")
    assert DecimalType.new(" 49.99 ") == Decimal.new("49.99")
  end

  test "converts integers and floats" do
    assert DecimalType.new(18) == Decimal.new(18)
    assert DecimalType.new(1.5) == Decimal.new("1.5")
  end

  test "is nil for nil and for what is not a number" do
    assert DecimalType.new(nil) == nil
    assert DecimalType.new("ten pounds") == nil
    assert DecimalType.new("12abc") == nil
  end

  test "is a registered primitive" do
    assert Dobro.Schema.Types.type_module(:decimal) == DecimalType
  end
end
