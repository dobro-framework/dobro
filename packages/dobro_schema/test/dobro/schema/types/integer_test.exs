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
end
