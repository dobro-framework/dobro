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

  test "min and max bound the value, inclusively" do
    assert DecimalType.validate(Decimal.new("0"), {:min, 0}) == :ok
    assert DecimalType.validate(Decimal.new("-0.01"), {:min, 0}) == {:error, :too_small}
    assert DecimalType.validate(Decimal.new("100"), {:max, 100}) == :ok
    assert DecimalType.validate(Decimal.new("100.01"), {:max, 100}) == {:error, :too_large}
  end

  test "max_scale allows at most that many decimal places, ignoring trailing zeros" do
    assert DecimalType.validate(Decimal.new("12.34"), {:max_scale, 2}) == :ok
    assert DecimalType.validate(Decimal.new("12.50"), {:max_scale, 1}) == :ok
    assert DecimalType.validate(Decimal.new("1200"), {:max_scale, 0}) == :ok

    assert DecimalType.validate(Decimal.new("12.345"), {:max_scale, 2}) ==
             {:error, :too_many_decimal_places}
  end

  test "nil passes: presence is required's job" do
    assert DecimalType.validate(nil, {:min, 0}) == :ok
    assert DecimalType.validate(nil, {:max_scale, 2}) == :ok
  end

  test "is a registered primitive" do
    assert Dobro.Schema.Types.type_module(:decimal) == DecimalType
  end
end
