defmodule Dobro.Domain.Id do
  @moduledoc """
  Generates unique identifiers for domain messages and entities.

  Every id is a UUIDv7 (RFC 9562) at millisecond precision: a 48-bit Unix time
  in milliseconds, then 74 random bits, with the version and variant set. Ids
  made later sort after earlier ones across milliseconds, but nothing should
  order by an id: order by the column that means the order (a position, a
  version, a timestamp).

  Domain code does not import Ecto, so this generates the id itself.
  """

  @doc "Generates a new UUIDv7 string, in lower case."
  @spec generate() :: String.t()
  def generate do
    milliseconds = System.os_time(:millisecond)
    <<rand_a::12, rand_b::62, _::6>> = :crypto.strong_rand_bytes(10)

    <<milliseconds::48, 7::4, rand_a::12, 2::2, rand_b::62>>
    |> Base.encode16(case: :lower)
    |> then(fn <<a::8-binary, b::4-binary, c::4-binary, d::4-binary, e::12-binary>> ->
      "#{a}-#{b}-#{c}-#{d}-#{e}"
    end)
  end
end
