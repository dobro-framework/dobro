defmodule Dobro.Domain.IdTest do
  use ExUnit.Case, async: true

  alias Dobro.Domain.Id

  test "generates RFC 4122 version 4 UUIDs" do
    for _ <- 1..50 do
      id = Id.generate()

      assert id =~
               ~r/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
    end
  end

  test "generates distinct ids" do
    ids = for _ <- 1..100, do: Id.generate()
    assert length(Enum.uniq(ids)) == 100
  end
end
