defmodule Dobro.Infra.Data.Query.Runner do
  @moduledoc """
  Executes compiled read-repository query definitions.
  """

  alias Dobro.Infra.Data.Mappings
  alias Dobro.Infra.Data.Query.{Computed, Exists, FacetRunner, ListRunner, One, Spec}

  @doc """
  Runs `query_module` defined on `repo_module` with `args` and optional context.

  Selection is read from `context.selection` when present. `opts` are for the
  caller to say what it needs of a list: `count: :skip` when it reads no total
  (an enrich loader), whatever the query's own `count`.

  Enrich runs after mappings, so its paths and the selection both name the
  result's fields (e.g. a `rest:` association's own fields, spread from their
  container).
  """
  @spec run(module(), module(), map(), term(), keyword()) :: term()
  def run(repo_module, query_module, args, context \\ nil, opts \\ []) do
    spec = read_rest_whole(query_module.__spec__(), repo_mappings(repo_module))

    result =
      case spec.type do
        :one -> One.run(repo_module, spec, args, context)
        :list -> ListRunner.run(repo_module, spec, args, context, opts)
        :exists -> Exists.run(repo_module, spec, args, context)
        :facet -> FacetRunner.run(repo_module, spec, args, context)
      end

    result
    |> apply_computed(spec, context)
    |> apply_mappings(repo_module, spec.type)
    |> apply_enrich(spec, context)
  end

  # A `rest:` association's rows hold their fields in a container, and each
  # its own member's (see `Dobro.Infra.Data.Mappings`): a selection cannot
  # narrow them by column, so they are read whole.
  defp read_rest_whole(%Spec{preloads: preloads} = spec, mappings) when preloads != [] do
    whole = Mappings.rest_associations(mappings)

    %{
      spec
      | preloads:
          Enum.map(preloads, fn preload ->
            if preload.name in whole, do: Map.put(preload, :whole, true), else: preload
          end)
    }
  end

  defp read_rest_whole(spec, _mappings), do: spec

  defp apply_computed({:ok, result}, %Spec{type: type} = spec, context)
       when type in [:one, :list],
       do: {:ok, Computed.run(result, spec, context)}

  defp apply_computed(other, _spec, _context), do: other

  defp apply_enrich({:ok, result}, %Spec{enriches: enriches}, context)
       when is_list(enriches) and enriches != [] do
    {:ok, Dobro.App.Enrich.run(result, enriches, context)}
  end

  defp apply_enrich(other, _spec, _context), do: other

  defp apply_mappings({:ok, result}, repo_module, :one) do
    {:ok, Mappings.apply_to_result(result, repo_mappings(repo_module))}
  end

  defp apply_mappings({:ok, %{entries: entries} = page}, repo_module, :list)
       when is_list(entries) do
    mappings = repo_mappings(repo_module)

    {:ok, %{page | entries: Enum.map(entries, &Mappings.apply_to_result(&1, mappings))}}
  end

  defp apply_mappings({:ok, %{items: items} = page}, repo_module, :list) when is_list(items) do
    mappings = repo_mappings(repo_module)

    {:ok, %{page | items: Enum.map(items, &Mappings.apply_to_result(&1, mappings))}}
  end

  defp apply_mappings(other, _repo_module, _type), do: other

  defp repo_mappings(repo_module) do
    if function_exported?(repo_module, :__mappings__, 0) do
      repo_module.__mappings__()
    else
      Mappings.empty()
    end
  end
end
