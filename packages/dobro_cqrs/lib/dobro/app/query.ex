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

      Module.register_attribute(__MODULE__, :dobro_enriches, accumulate: true)
      @before_compile Dobro.App.Query
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    enriches = env.module |> Module.get_attribute(:dobro_enriches) |> Enum.reverse()

    quote do
      @doc false
      # The records its result names by id, named by their owners after its
      # handler builds the result (`enrich/2`).
      def __enriches__, do: unquote(Macro.escape(enriches))
    end
  end

  @doc """
  Names the records the query's result refers to by id, for a result its
  handler builds (a read repo's `defquery` declares its own): the same
  declaration as a `defquery`'s, run by the query's route on the handler's
  result, before it is cast. See `Dobro.App.Enrich`.

      enrich [[:effective, :overrides]],
        key: :place_id, into: :place,
        api: {Places.Ports.PlacesApi, :list_place_options}

  Only `api:` and `with:` loaders: a query names records through their
  owner's API, never a read repo's query (`from:`).
  """
  defmacro enrich(path_or_decl, decl \\ nil) do
    args = if is_nil(decl), do: [path_or_decl], else: [path_or_decl, decl]

    spec =
      Dobro.App.Enrich.spec!(args, __CALLER__,
        refuse: [
          from: "is a read repo's loader: a query names records through their owner's api:"
        ]
      )

    quote do
      @dobro_enriches unquote(Macro.escape(spec))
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
