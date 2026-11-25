defmodule Dobro.App.Query do
  @moduledoc """
  Query macro
  """

  defmacro __using__(_opts) do
    quote do
      # The request's field selection travels on the query, not the context,
      # so a handler passing its context on never passes the selection with it.
      @dobro_struct_extras [__meta__: %{}]
      use Dobro.App.Schema
      import Dobro.App.Query
    end
  end

  @doc "The field selection a query was asked with (`nil`: every field)."
  @spec selection(struct()) :: Dobro.App.Selection.t() | nil
  def selection(%{__meta__: %{selection: selection}}), do: selection
  def selection(_query), do: nil

  @doc false
  def put_selection(%{__meta__: meta} = query, selection) when is_map(meta),
    do: %{query | __meta__: Map.put(meta, :selection, selection)}

  def put_selection(query, _selection), do: query

  defmacro payload(do: block) do
    quote do
      schema do
        unquote(block)
      end
    end
  end
end
