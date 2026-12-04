defmodule Dobro.Schema.Modules do
  @moduledoc """
  Whether a field's type could be a module Dobro defines (a contract, a value
  object, an enum, a oneof).
  """

  @doc """
  True when `type` is an Elixir module name (`MyApp.Status`), not a primitive
  type (`:id`, `:string`).

  Checked before asking whether such a module exists: in dev and test (code
  loaded on demand) the code server searches the whole code path for a name
  no module has, every time, which every primitive field would pay on every
  cast. Only Elixir modules define Dobro's types, so an atom that names none
  needs no search.
  """
  @spec elixir?(term()) :: boolean()
  def elixir?(type) when is_atom(type) and not is_nil(type),
    do: match?("Elixir." <> _, Atom.to_string(type))

  def elixir?(_type), do: false
end
