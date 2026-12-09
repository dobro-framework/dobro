defmodule Dobro.Domain.Identity do
  @moduledoc """
  The stable string an aggregate's identity is known by: its actor's key and
  its event stream both use it.

  A scalar identity is its own string. A map identity is its fields, sorted by
  name, as `name:value` pairs joined by `:`. A field holding a value (a value
  object, a contract or a plain map) is spread into prefixed fields first, so
  `%{subject: %{type: "case", id: "1"}}` is `"subject_id:1:subject_type:case"`:
  the same string as an identity that keeps those two fields flat, whichever
  struct (the command's contract or the aggregate's value object) carries it.
  """

  @doc "Returns the identity's stable string."
  @spec key(term()) :: String.t()
  def key(identity) do
    case fields(identity) do
      nil ->
        to_string(identity)

      fields ->
        fields
        |> pairs(nil)
        |> Enum.sort()
        |> Enum.map_join(":", fn {name, value} -> "#{name}:#{value}" end)
    end
  end

  defp pairs(map, prefix) do
    Enum.flat_map(map, fn {name, value} ->
      name = if prefix, do: "#{prefix}_#{name}", else: to_string(name)

      case fields(value) do
        nil -> [{name, value}]
        fields -> pairs(fields, name)
      end
    end)
  end

  # A Dobro schema struct or plain map is spread; any other struct (a date, a
  # decimal) is a scalar that knows its own string.
  defp fields(value) when is_struct(value) do
    module = value.__struct__

    if function_exported?(module, :__schema__, 0), do: Map.from_struct(value)
  end

  defp fields(value) when is_map(value), do: value
  defp fields(_value), do: nil
end
