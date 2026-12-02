defmodule Dobro.Domain.IdTest do
  use ExUnit.Case, async: true

  alias Dobro.Domain.Id

  test "generates RFC 9562 version 7 UUIDs" do
    for _ <- 1..50 do
      id = Id.generate()

      assert id =~
               ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
    end
  end

  test "carries the time it was made, in milliseconds" do
    before = System.os_time(:millisecond)
    id = Id.generate()
    later = System.os_time(:millisecond)

    assert timestamp(id) in before..later
  end

  test "ids made in later milliseconds sort after earlier ones" do
    first = Id.generate()
    Process.sleep(2)
    second = Id.generate()

    assert first < second
  end

  test "generates distinct ids" do
    ids = for _ <- 1..1_000, do: Id.generate()
    assert length(Enum.uniq(ids)) == 1_000
  end

  defp timestamp(id) do
    <<milliseconds::48, _::80>> = id |> String.replace("-", "") |> Base.decode16!(case: :lower)
    milliseconds
  end
end
