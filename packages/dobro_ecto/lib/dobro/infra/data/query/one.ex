defmodule Dobro.Infra.Data.Query.One do
  @moduledoc false

  import Ecto.Query

  alias Dobro.Infra.Data.Query.{Helpers, Spec, StrategyOpts}

  def run(repo_module, %Spec{} = spec, args, context) do
    selection = Helpers.selection(context)
    mappings = repo_mappings(repo_module)
    id = args |> lookup_key(spec.id_field) |> to_columns(mappings)
    strategy_opts = StrategyOpts.build(repo_module, context, spec)

    # Every read projects the spec's declared fields, narrowed by the
    # selection when there is one, and postloads its preloads into the map. A
    # nil selection means every declared field and preload, as for lists.
    queryable =
      spec
      |> build_queryable(repo_module, args, context)
      |> apply_id_filter(spec, id)
      |> apply_projection(spec, selection, mappings, context)

    case repo_module.one(queryable, strategy_opts) do
      {:ok, result} when not is_nil(result) ->
        {:ok,
         postload_associations(
           result,
           spec.schema,
           spec.preloads,
           selection,
           mappings,
           parent_prefix(repo_module, context),
           context
         )}

      other ->
        other
    end
  end

  defp build_queryable(%Spec{query: {mod, fun, 2}}, _repo_module, args, context),
    do: apply(mod, fun, [args, context])

  defp build_queryable(%Spec{root_binding: binding} = spec, repo_module, _args, _context)
       when not is_nil(binding) do
    from(s in Helpers.base_queryable(repo_module, spec), as: ^binding)
  end

  defp build_queryable(%Spec{} = spec, repo_module, _args, _context),
    do: Helpers.base_queryable(repo_module, spec)

  # A composite key (`id_field: [:a, :b]`) looks the record up by every field.
  defp lookup_key(args, id_fields) when is_list(id_fields),
    do: Enum.map(id_fields, &{&1, Map.fetch!(args, &1)})

  defp lookup_key(args, id_field), do: [{id_field, Map.fetch!(args, id_field)}]

  # The key names fields: look a field the repo maps (a value spread over its
  # columns) up by its columns, as the write repo does.
  defp to_columns(key, %{fields: fields}) when map_size(fields) == 0, do: key

  defp to_columns(key, %{fields: fields}),
    do: key |> Map.new() |> Dobro.Infra.Data.Mappings.to_columns(fields) |> Enum.to_list()

  defp apply_id_filter(queryable, spec, key) do
    Enum.reduce(key, queryable, fn {id_field, id}, query ->
      filter_by(query, spec, id_field, id)
    end)
  end

  defp filter_by(queryable, _spec, id_field, id) when is_atom(queryable) do
    from(row in queryable, where: field(row, ^id_field) == ^id)
  end

  defp filter_by(%Ecto.Query{} = queryable, spec, id_field, id) do
    case spec.root_binding do
      binding when is_atom(binding) ->
        from([{^binding, row}] in queryable, where: field(row, ^id_field) == ^id)

      _ ->
        from(row in queryable, where: field(row, ^id_field) == ^id)
    end
  end

  # `:one` queries must declare fields (see `Dobro.Infra.Data.Query.Definition`);
  # one that declares none still returns its row, with preloads postloaded.
  defp apply_projection(queryable, %{fields: fields}, _selection, _mappings, _context)
       when map_size(fields) == 0,
       do: queryable

  defp apply_projection(queryable, spec, selection, mappings, context) do
    preloads = selected_preloads(spec.preloads, selection, mappings)
    foreign_keys = foreign_keys_for_preloads(spec.schema, preloads)

    needed =
      spec
      |> Helpers.needed_fields(selection, nil)
      |> Kernel.++(foreign_keys)
      |> Enum.uniq()

    # A preload's foreign key is selected even when the query does not declare it,
    # so the association can be postloaded.
    fields =
      Enum.reduce(foreign_keys, Helpers.select_fields(spec), fn key, acc ->
        Map.put_new(acc, key, {:column, spec.root_binding, key})
      end)

    # Map `select` cannot combine with query `preload` — associations are
    # postloaded into the result map after fetch (see postload_associations/7).
    queryable
    |> Helpers.apply_joins(spec, needed, context)
    |> Helpers.apply_select(fields, needed)
  end

  defp postload_associations(result, schema, preloads, selection, mappings, parent, context) do
    Enum.reduce(preloads, result, fn preload_spec, acc ->
      if Helpers.preload_selected?(preload_spec.name, selection, mappings) do
        load_assoc_into_map(acc, schema, preload_spec, selection, parent, context)
      else
        acc
      end
    end)
  end

  defp load_assoc_into_map(
         result,
         root_schema,
         %{name: name} = preload_spec,
         selection,
         parent,
         context
       ) do
    case root_schema.__schema__(:association, name) do
      %Ecto.Association.BelongsTo{owner_key: owner_key, related_key: related_key} ->
        case Map.get(result, owner_key) do
          nil ->
            Map.put(result, name, nil)

          fk ->
            prefix = Helpers.resolve_prefix(Map.get(preload_spec, :prefix), context) || parent
            repo_opts = Helpers.prefix_repo_opts(prefix)

            assoc =
              preload_spec
              |> Helpers.assoc_preload_query(selection, context)
              |> where([row], field(row, ^related_key) == ^fk)
              |> then(fn q -> Dobro.Infra.Repo.one(q, repo_opts) end)

            Map.put(result, name, assoc)
        end

      %Ecto.Association.Has{owner_key: owner_key} = assoc ->
        case Map.get(result, owner_key) do
          nil ->
            Map.put(result, name, [])

          fk ->
            prefix = Helpers.resolve_prefix(Map.get(preload_spec, :prefix), context) || parent
            repo_opts = Helpers.prefix_repo_opts(prefix)

            rows =
              preload_spec
              |> has_rows_query(assoc, fk, selection, context)
              |> Dobro.Infra.Repo.all(repo_opts)

            Map.put(result, name, rows)
        end

      _ ->
        result
    end
  end

  @doc false
  # A parent's rows of a has-many association, as an Ecto preload reads them:
  # only the rows its `where:` admits (e.g. a polymorphic owner's type), in its
  # `preload_order` (e.g. a list by position).
  @spec has_rows_query(map(), Ecto.Association.Has.t(), term(), term(), term()) ::
          Ecto.Query.t()
  def has_rows_query(preload_spec, %Ecto.Association.Has{} = assoc, fk, selection, context) do
    preload_spec
    |> Helpers.assoc_preload_query(selection, context)
    |> where([row], field(row, ^assoc.related_key) == ^fk)
    |> in_association_where(assoc.where)
    |> in_preload_order(assoc.preload_order)
  end

  defp in_association_where(query, conditions) when conditions in [nil, []], do: query

  defp in_association_where(query, conditions) when is_list(conditions) do
    Enum.reduce(conditions, query, fn
      {name, nil}, query ->
        where(query, [row], is_nil(field(row, ^name)))

      {name, {:not, nil}}, query ->
        where(query, [row], not is_nil(field(row, ^name)))

      {name, {:in, values}}, query ->
        where(query, [row], field(row, ^name) in ^values)

      {name, condition}, _query when is_tuple(condition) ->
        raise ArgumentError,
              "unsupported association where condition #{inspect(condition)} on #{inspect(name)}"

      {name, value}, query ->
        where(query, [row], field(row, ^name) == ^value)
    end)
  end

  defp in_preload_order(query, order) when order in [nil, []], do: query
  defp in_preload_order(query, {m, f, a}), do: in_preload_order(query, apply(m, f, a))
  defp in_preload_order(query, order) when is_list(order), do: order_by(query, ^order)

  defp selected_preloads(preloads, selection, mappings) do
    Enum.filter(preloads, &Helpers.preload_selected?(&1.name, selection, mappings))
  end

  # Like an Ecto preload, a postloaded association without its own prefix reads
  # from the parent row's schema: the tenant's, for a schema-per-tenant repo.
  defp parent_prefix(repo_module, context) do
    if function_exported?(repo_module, :strategy, 0) and
         repo_module.strategy() == Dobro.Infra.Data.ReadRepo.SchemaStrategy do
      Helpers.resolve_prefix(:tenant, context)
    end
  end

  defp repo_mappings(repo_module) do
    if function_exported?(repo_module, :__mappings__, 0) do
      repo_module.__mappings__()
    else
      Dobro.Infra.Data.Mappings.empty()
    end
  end

  defp foreign_keys_for_preloads(_schema, []), do: []

  defp foreign_keys_for_preloads(schema, preloads) do
    Enum.flat_map(preloads, fn %{name: name} ->
      case schema.__schema__(:association, name) do
        %Ecto.Association.BelongsTo{owner_key: key} -> [key]
        %Ecto.Association.Has{owner_key: key} -> [key]
        _ -> []
      end
    end)
  end
end
