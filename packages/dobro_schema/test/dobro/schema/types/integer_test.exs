defmodule Dobro.Schema.Types.IntegerTest do
  use ExUnit.Case, async: true

  alias Dobro.Schema.Types.Integer, as: IntegerType

  test "min and max bound the value, inclusively" do
    assert IntegerType.validate(1, {:min, 1}) == :ok
    assert IntegerType.validate(0, {:min, 1}) == {:error, :too_small}
    assert IntegerType.validate(120, {:max, 120}) == :ok
    assert IntegerType.validate(121, {:max, 120}) == {:error, :too_large}
  end

  test "nil passes: presence is required's job" do
    assert IntegerType.validate(nil, {:min, 1}) == :ok
    assert IntegerType.validate(nil, {:max, 1}) == :ok
  end

  test "cast reads an integer or a whole integer string" do
    assert IntegerType.cast(12) == {:ok, 12}
    assert IntegerType.cast("12") == {:ok, 12}
    assert IntegerType.cast(" 12 ") == {:ok, 12}
    assert IntegerType.cast("-3") == {:ok, -3}
  end

  test "cast treats nil and blank as absent" do
    assert IntegerType.cast(nil) == {:ok, nil}
    assert IntegerType.cast("") == {:ok, nil}
  end

  test "cast refuses a string that is not a whole integer" do
    assert IntegerType.cast("12abc") == :error
    assert IntegerType.cast("abc") == :error
    assert IntegerType.cast("0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b") == :error
    assert IntegerType.cast(1.5) == :error
  end

  test "new is nil for what cast refuses, never the leading digits" do
    assert IntegerType.new("12abc") == nil
    assert IntegerType.new("0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b") == nil
    assert IntegerType.new("12") == 12
  end
end
