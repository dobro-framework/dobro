defmodule Dobro.Infra.Data.Query.Enrich do
  @moduledoc false

  alias Dobro.App.{ExecutionContext, Selection}
  alias Dobro.Infra.Data.Query.Helpers
  alias Dobro.Infra.Data.ReadRepo.Context, as: RepoContext

  @type loader ::
          {module(), atom()}
          | {:query, repo :: module(), query_module :: module()}
          | {:api, port :: module(), route :: atom()}

  @type enrich_spec :: %{
          required(:path) => [atom() | [atom()]],
          required(:key) => atom(),
          required(:into) => atom(),
          required(:with) => loader()
        }

  @doc """
  Batch-enriches query results by foreign key.

  Collects `key` values under each enrich `path`, calls each distinct loader
  once, then puts results under `into`.

  A path walks maps and lists at any depth: `[:provisions, :points]` reaches
  every point of every provision. A step may name several fields
  (`[:provisions, [:line, :lines], :amount]`): the nodes under any of them. A
  `key` holding a list of ids (`musician_person_ids`) puts the list of their
  values under `into`, in the ids' order, without ids that have none.

  Loaders:

  - `{:api, port, route}` — the owning context's API, through its port: runs
    `port.adapter().route(%{ids: ids}, ExecutionContext.system(tenant))` and indexes its
    `%{items: items}` by `:id`. The system actor, as a name shows whatever the reader may
    do in the owning context. A route called inside another reads whole results, so every
    field its contract declares is loaded.
  - `{module, fun}` — `fun(ids, context)` returns `%{id => value}`
  - `{:query, repo, query_module}` — runs `repo.run(query_module, %{ids: ids, query: ...},
    context, count: :skip)` and indexes `%{items: items}` (or `:entries`) by `:id`. It is
    called as a loader: no count, and without the read's selection, so every field the
    query declares is loaded.
  """
  @spec run(term(), [enrich_spec()], term()) :: term()
  def run(result, [], _context), do: result

  def run(%{items: items} = page, enriches, context) when is_list(items) do
    %{page | items: apply_many(items, enriches, context)}
  end

  def run(%{entries: entries} = page, enriches, context) when is_list(entries) do
    %{page | entries: apply_many(entries, enriches, context)}
  end

  def run(row, enriches, context) when is_map(row) do
    case apply_many([row], enriches, context) do
      [enriched] -> enriched
      _ -> row
    end
  end

  def run(other, _enriches, _context), do: other

  defp apply_many(rows, enriches, context) do
    selection = Helpers.selection(context)

    enriches
    |> Enum.filter(&selected?(&1, selection))
    |> Enum.group_by(& &1.with)
    |> Enum.reduce(rows, fn {loader, group}, acc_rows ->
      ids =
        acc_rows
        |> Enum.flat_map(fn row -> Enum.flat_map(group, &collect_ids(row, &1)) end)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      options = call_loader(loader, ids, context)
      Enum.map(acc_rows, fn row -> Enum.reduce(group, row, &stitch(&2, &1, options)) end)
    end)
  end

  defp selected?(_enrich, nil), do: true

  defp selected?(%{path: path, into: into}, %Selection{} = selection) do
    selection
    |> walk_selection(path)
    |> Enum.any?(fn
      :field_selected ->
        true

      %Selection{} = nested ->
        Map.has_key?(nested.associations, into) or MapSet.member?(nested.fields, into)
    end)
  end

  # The selections the path reaches (a step naming several fields may reach
  # several). A final step present only in `fields` (e.g. list_of) gives
  # `:field_selected` — nested `into` selection is not available.
  defp walk_selection(selection, []), do: [selection]

  defp walk_selection(%Selection{associations: associations, fields: fields}, [step | rest]) do
    step
    |> List.wrap()
    |> Enum.flat_map(fn name ->
      cond do
        Map.has_key?(associations, name) -> walk_selection(Map.fetch!(associations, name), rest)
        rest == [] and MapSet.member?(fields, name) -> [:field_selected]
        true -> []
      end
    end)
  end

  defp collect_ids(row, %{path: path, key: key}) do
    row
    |> nodes_at(path)
    |> Enum.flat_map(&(&1 |> get(key) |> List.wrap()))
  end

  defp stitch(row, %{path: path, key: key, into: into}, options) do
    update_nodes(row, path, &attach_into(&1, key, into, options))
  end

  defp attach_into(map, key, into, options) do
    map = atomize_string_keys(map)

    case Map.get(map, key) do
      ids when is_list(ids) ->
        Map.put(map, into, ids |> Enum.map(&Map.get(options, &1)) |> Enum.reject(&is_nil/1))

      id ->
        Map.put(map, into, Map.get(options, id))
    end
  end

  # The maps at the end of `path`, through maps and lists at any depth.
  defp nodes_at(list, path) when is_list(list), do: Enum.flat_map(list, &nodes_at(&1, path))
  defp nodes_at(map, []) when is_map(map), do: [map]

  defp nodes_at(map, [step | rest]) when is_map(map) do
    step
    |> List.wrap()
    |> Enum.flat_map(&nodes_at(get(map, &1), rest))
  end

  defp nodes_at(_other, _path), do: []

  # Applies `fun` to each map at the end of `path`, keeping the shape around it.
  defp update_nodes(list, path, fun) when is_list(list),
    do: Enum.map(list, &update_nodes(&1, path, fun))

  defp update_nodes(map, [], fun) when is_map(map), do: fun.(map)

  defp update_nodes(map, [step | rest], fun) when is_map(map) do
    step
    |> List.wrap()
    |> Enum.reduce(map, fn name, acc ->
      case get(acc, name) do
        nil -> acc
        value -> Map.put(prefer_atom_key(acc, name), name, update_nodes(value, rest, fun))
      end
    end)
  end

  defp update_nodes(other, _path, _fun), do: other

  defp prefer_atom_key(map, key) when is_atom(key) do
    str = Atom.to_string(key)

    if Map.has_key?(map, key) do
      map
    else
      case Map.pop(map, str) do
        {nil, _} -> map
        {value, rest} -> Map.put(rest, key, value)
      end
    end
  end

  defp get(map, key) when is_map(map) and is_atom(key) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end

  defp atomize_string_keys(map) do
    if Enum.any?(Map.keys(map), &is_binary/1) do
      Map.new(map, fn
        {k, v} when is_binary(k) ->
          try do
            {String.to_existing_atom(k), v}
          rescue
            ArgumentError -> {k, v}
          end

        {k, v} ->
          {k, v}
      end)
    else
      map
    end
  end

  defp call_loader(_loader, [], _context), do: %{}

  defp call_loader({mod, fun}, ids, context) when is_atom(mod) and is_atom(fun) do
    apply(mod, fun, [ids, context])
  end

  defp call_loader({:api, port, route}, ids, context) do
    case apply(port.adapter(), route, [%{ids: ids}, ExecutionContext.system(tenant(context))]) do
      {:ok, %{items: items}} when is_list(items) -> items |> Enum.map(&plain/1) |> index_by_id()
      _ -> %{}
    end
  end

  defp call_loader({:query, repo, query_module}, ids, context) do
    page_size = max(length(ids), 1)

    args = %{
      ids: ids,
      query: %{page: 1, page_size: page_size}
    }

    # A loader wants every option's declared fields, and never a count.
    case repo.run(query_module, args, without_selection(context), count: :skip) do
      {:ok, %{items: items}} when is_list(items) -> index_by_id(items)
      {:ok, %{entries: entries}} when is_list(entries) -> index_by_id(entries)
      _ -> %{}
    end
  end

  defp without_selection(%RepoContext{} = context), do: %{context | selection: nil}
  defp without_selection(%ExecutionContext{} = context), do: %{context | selection: nil}
  defp without_selection(context), do: context

  defp tenant(%{tenant: tenant}), do: tenant
  defp tenant(_context), do: nil

  # An API's result is its contract's structs; a read's values are maps.
  defp plain(%_{} = struct), do: Map.from_struct(struct)
  defp plain(map), do: map

  defp index_by_id(items) do
    Map.new(items, fn item ->
      id = Map.get(item, :id) || Map.get(item, "id")
      {id, item}
    end)
  end
end
