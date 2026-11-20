defmodule Dobro.Infra.Data.Query.Computed do
  @moduledoc false

  alias Dobro.Infra.Data.Query.{Helpers, Spec}

  @doc """
  Puts each selected computed field (`field :name, compute: fun, from: [...]`)
  on a `:one` row or on each item of a `:list` page. A nil selection selects
  every computed field.
  """
  @spec run(term(), Spec.t(), term()) :: term()
  def run(result, %Spec{computed: computed}, _context) when map_size(computed) == 0, do: result

  def run(result, %Spec{type: type, computed: computed}, context) do
    selection = Helpers.selection(context)

    funs =
      for {name, %{compute: {mod, fun}}} <- computed,
          Helpers.computed_selected?(name, selection),
          do: {name, apply(mod, fun, [])}

    # Columns read only to compute fields are not part of the result.
    hidden = computed |> Enum.flat_map(fn {_, %{hidden: hidden}} -> hidden end) |> Enum.uniq()

    apply_to(result, type, &(&1 |> compute(funs) |> Map.drop(hidden)))
  end

  defp apply_to(%{items: items} = page, :list, fun) when is_list(items),
    do: %{page | items: Enum.map(items, fun)}

  defp apply_to(%{entries: entries} = page, :list, fun) when is_list(entries),
    do: %{page | entries: Enum.map(entries, fun)}

  defp apply_to(row, :one, fun) when is_map(row), do: fun.(row)
  defp apply_to(other, _type, _fun), do: other

  defp compute(row, funs) do
    Enum.reduce(funs, row, fn {name, fun}, acc -> Map.put(acc, name, fun.(row)) end)
  end
end
