defmodule Dobro.App.Enrich do
  @moduledoc """
  Names the records a result refers to by id, from their owners: batches the
  ids under each enrich's `path`, calls each distinct loader once, and puts
  what it returns under `into` beside the id.

  Naming another context's records is an application concern (it calls the
  owner's API), so it runs wherever a result is built:

    * a read repo's `defread` declares `enrich` for the rows it reads
      (`dobro_ecto`, which adds a loader of its own, `from:`);
    * a query declares `enrich` (`Dobro.App.QueryDefinition.defquery/2`) for a
      result its handler builds, and its route runs them on that result.

  A path walks maps and lists at any depth: `[:provisions, :points]` reaches
  every point of every provision. A step may name several fields
  (`[:provisions, [:line, :lines], :amount]`): the nodes under any of them. A
  `key` holding a list of ids (`musician_person_ids`) puts the list of their
  values under `into`, in the ids' order, without ids that have none.

  Loaders:

    * `{:api, port, route}` (`api: {Port, :route}`): the owning context's API,
      through its port. It runs `port.adapter().route(%{ids: ids},
      ExecutionContext.system(tenant))` and indexes its `%{items: items}` by
      `:id`: the system actor, as a name shows whatever the reader may do in
      the owning context. A route called inside another reads whole results,
      so every field its contract declares is loaded.
    * `{module, fun}` (`with: {Mod, :fun}`): `fun(ids, context)` returns
      `%{id => value}`.
    * `{:mfa, module, fun, extra}`: `fun(ids, context, extra...)` returns
      `%{id => value}`. For a loader another package compiles (a read repo's
      `from:`).

  `context` is the read's: anything with `selection` and `tenant` (an
  `ExecutionContext`, or a read repo's context). An enrich runs only when the
  selection reaches its `into` (or there is no selection).
  """

  alias Dobro.App.{ExecutionContext, Selection}

  @type loader ::
          {module(), atom()}
          | {:api, port :: module(), route :: atom()}
          | {:mfa, module(), atom(), list()}

  @type enrich_spec :: %{
          required(:path) => [atom() | [atom()]],
          required(:key) => atom(),
          required(:into) => atom(),
          required(:with) => loader()
        }

  @doc """
  An `enrich` declaration's spec, as it is written: `enrich key: ..., into:
  ..., api: ...` (a key on the result's own row), `enrich :field, ...` or
  `enrich [:path, ...], ...`.

  `loaders` compiles loader options beyond `api:` and `with:`, by option
  (`dobro_ecto` gives `from:`); `refuse` names options to reject with a
  reason. Raises `ArgumentError` on a malformed declaration.
  """
  @spec spec!(list(), Macro.Env.t(), keyword()) :: enrich_spec()
  def spec!(args, env, opts \\ []) do
    {path, decl} = parse_args!(args)
    key = Keyword.get(decl, :key) || raise ArgumentError, "enrich requires key:"
    into = Keyword.get(decl, :into) || raise ArgumentError, "enrich requires into:"

    unless is_atom(key) and is_atom(into) do
      raise ArgumentError,
            "enrich key:/into: must be atoms, got key: #{inspect(key)}, into: #{inspect(into)}"
    end

    %{path: path, key: key, into: into, with: loader!(decl, env, opts)}
  end

  # A key on the result's own row: `enrich key: :branch_id, into: :branch, ...`.
  defp parse_args!([decl]) when is_list(decl) and decl != [] do
    if Keyword.keyword?(decl), do: {[], decl}, else: parse_args!({:invalid, decl})
  end

  defp parse_args!([path, decl]) when is_atom(path) and is_list(decl), do: {[path], decl}

  # A path is a list of steps; a step is a field, or a list of fields (the
  # nodes under any of them).
  defp parse_args!([path, decl]) when is_list(path) and is_list(decl) do
    unless path != [] and Enum.all?(path, &step?/1) do
      raise ArgumentError,
            "enrich path must be a non-empty list of atoms (or lists of atoms), got: " <>
              inspect(path)
    end

    {path, decl}
  end

  defp parse_args!(other) do
    raise ArgumentError,
          "enrich expects `enrich :field, key: ..., into: ..., api: {Port, :route}` " <>
            "or `with: {Mod, :fun}`, got: #{Macro.to_string({:enrich, [], List.wrap(other)})}"
  end

  defp step?(step) when is_atom(step), do: true
  defp step?(step) when is_list(step), do: step != [] and Enum.all?(step, &is_atom/1)
  defp step?(_step), do: false

  defp loader!(decl, env, opts) do
    extra = Keyword.get(opts, :loaders, [])
    refused = Keyword.get(opts, :refuse, [])
    names = [:api, :with | Keyword.keys(extra)] ++ Keyword.keys(refused)

    case Keyword.take(decl, names) do
      [{name, value}] ->
        cond do
          Keyword.has_key?(refused, name) ->
            raise ArgumentError, "enrich #{name}: #{Keyword.fetch!(refused, name)}"

          name == :api ->
            api!(value, env)

          name == :with ->
            with!(value, env)

          true ->
            Keyword.fetch!(extra, name).(value, env)
        end

      [] ->
        raise ArgumentError,
              "enrich requires one of " <>
                Enum.map_join([:api, :with | Keyword.keys(extra)], ", ", &"#{&1}:")

      _ ->
        raise ArgumentError,
              "enrich accepts only one of " <>
                Enum.map_join([:api, :with | Keyword.keys(extra)], ", ", &"#{&1}:")
    end
  end

  defp with!({mod, fun}, env) when is_atom(fun), do: {Macro.expand(mod, env), fun}
  defp with!({mod, fun, 2}, env) when is_atom(fun), do: {Macro.expand(mod, env), fun}

  defp with!(other, _env) do
    raise ArgumentError,
          "enrich with: expects {Module, :function} or {Module, :function, 2}, got: #{inspect(other)}"
  end

  defp api!({port, route}, env) when is_atom(route), do: {:api, Macro.expand(port, env), route}

  defp api!(other, _env) do
    raise ArgumentError, "enrich api: expects {Port, :route}, got: #{inspect(other)}"
  end

  @doc "Runs `enriches` on a result: a row, a page (`items` or `entries`), or anything else as is."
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
    selection = selection(context)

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

  defp call_loader({:mfa, mod, fun, extra}, ids, context) do
    apply(mod, fun, [ids, context | extra])
  end

  defp selection(%{selection: selection}), do: selection
  defp selection(_context), do: nil

  defp tenant(%{tenant: tenant}), do: tenant
  defp tenant(_context), do: nil

  # An API's result is its contract's structs; a read's values are maps.
  defp plain(%_{} = struct), do: Map.from_struct(struct)
  defp plain(map), do: map

  @doc "Indexes a loader's items by their `id`."
  @spec index_by_id([map()]) :: %{term() => map()}
  def index_by_id(items) do
    Map.new(items, fn item ->
      id = Map.get(item, :id) || Map.get(item, "id")
      {id, item}
    end)
  end
end
