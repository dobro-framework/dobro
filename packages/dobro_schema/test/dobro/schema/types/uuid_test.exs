defmodule Dobro.Schema.Types.UuidTest do
  use ExUnit.Case, async: true

  alias Dobro.Schema.Types.Uuid

  @uuid "0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b"

  test "cast keeps a canonical UUID, in lower case" do
    assert Uuid.cast(@uuid) == {:ok, @uuid}
    assert Uuid.cast(String.upcase(@uuid)) == {:ok, @uuid}
  end

  test "cast treats nil and blank as absent" do
    assert Uuid.cast(nil) == {:ok, nil}
    assert Uuid.cast("") == {:ok, nil}
  end

  test "cast refuses anything that is not a canonical UUID" do
    assert Uuid.cast("12") == :error
    assert Uuid.cast(12) == :error
    assert Uuid.cast("0190a1b2c3d47e5f8a6b7c8d9e0f1a2b") == :error
    assert Uuid.cast("0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2") == :error
    assert Uuid.cast("not-a-uuid") == :error
  end
end
