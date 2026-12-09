defmodule Dobro.Infra.Data.Query.Definition do
  @moduledoc """
  DSL for defining read-repository queries.

      defquery GetCategory, type: :one do
        fields [:id, :name, :identifier, :tenant_id]
        preload :tenant, TenantSchema, fields: [:id, :name]
      end

      defquery GetEntry, type: :one do
        fields [:id, :tenant_id, :data, :name, :import_id]

        preload :import, ImportSchema do
          preload :mapping, MappingSchema
        end
      end

      defquery ListCategories, type: :list do
        fields [:id, :name, :identifier, :tenant_id]

        join :tenant, type: :left do
          field :tenant_name, :name
        end

        join :region, through: :tenant do
          field :region_name, :name
        end

        field :name_upper,
          expr: dynamic([category: c], fragment("upper(?)", c.name))

        query fn args, _context ->
          from(c in schema(), as: :category)
          |> maybe_apply_tenant(args[:tenant_id])
        end
      end

  `:list` and `:one` queries must declare their projected fields with `field/1`,
  `fields/1`, and/or join `field/1`. Declared fields are filterable and sortable
  by default; pass `filterable: false` / `sortable: false` to opt out, or use
  top-level `filterable [...]` / `sortable [...]` to replace the allow-lists.

  Options:

  - `:type` — `:one`, `:list`, `:exists`, or `:facet` (required)
  - `:as` — repo function name. Defaults to `Macro.underscore` of the query
    module name (`ListCategories` → `:list_categories`); `:exists` queries append
    `?` (`CategoryExists` → `:category_exists?`). Pass an atom to override, or
    `false` / `nil` to skip defining a repo function.
  - `:binding` — override root Ecto binding (default: inferred from schema, e.g. `CategorySchema` → `:category`)
  - `:schema` — override schema when not set on `use ReadRepo`
  - `:id_field` — for `:one` queries, the args key used to look up the record (default: `:id`),
    or a list of keys for a composite key (e.g. `[:subject_type, :subject_id]`). A key the
    repo's `mappings:` spread over columns is looked up by them (`id_field: :subject`)
  - `:owners` — with a tenant-id strategy, who can own the rows: `[:tenant, :global]` (default) or
    `[:tenant]`. A lookup inside a tenant reads that tenant's rows and, with `:global`, global ones.
    A list or facet returns the owners the request asks for in `query.owner` (`:tenant` is the
    request tenant's rows, or every tenant's when working globally): by default the tenant's and
    global rows inside a tenant, and only global rows when working globally
  - `:default_limit` — default page size for `:list` queries (default: `10`)
  - `:max_limit` — the largest page size a caller may ask for (default: the larger of
    `:default_limit` and `500`); bigger requests get this many rows
  - `:default_order` — default sort when the client omits `order_by`, e.g. `[asc: :id]`
  - `:count` — list total strategy: `:exact` (default), `:estimated` (Postgres planner rows), or `:skip`
  - `:facets` — for `:facet` queries, allow-list of columns clients may request via `args.field`
    (returns a sorted distinct string list; no row metadata)

  Per-query options override defaults set on `use ReadRepo` via `query_defaults:`.

  A field the repo's `mappings:` spread over columns, as a write repo's do
  (`fields: [subject: {:spread, type: :subject_type, id: :subject_id}]`), is
  declared like a column (`fields [:id, :subject]`): its columns are read and
  returned as the one field, built as the write repo builds it. Like a
  computed field, it cannot be filtered or sorted: filter by its columns.

  Joins resolve from Ecto associations on the source schema. Use `through:` to join
  associations on an earlier join binding (e.g. `through: :tenant` chains onto `:tenant`).

  Explicit joins (no association required) accept `schema:`, `on: {left, right}`,
  optional `prefix: :tenant`, and `and_not_deleted: true`. The `on` left side may be
  a column atom or a `dynamic(...)` (e.g. JSON fragment). Join fields may use `expr:`.

  Batch enrichment (Dataloader-shaped, GraphQL-agnostic) attaches related values by FK:

      enrich :provisions,
        key: :place_id,
        into: :place,
        api: {MyApp.Places.Ports.PlacesApi, :list_place_options}

      enrich :notes,
        key: :template_id,
        into: :template,
        from: {NoteTemplateReadRepo, NoteTemplateReadRepo.ListNoteTemplateOptions}

      enrich :coverage,
        key: :purchaser_person_id,
        into: :purchaser_person,
        with: {PurchaserOptions, :load}

  Prefer `api: {Port, :route}` for a record another context owns: its API route
  takes `ids` and returns `%{items: [%{id: ...} | ...]}`, and runs as the system
  actor, so the owner keeps how its records are named. Use `from: {ReadRepo,
  QueryModule}` for a list-by-ids defquery of the context's own (`args.ids` →
  `%{items: [%{id: ...} | ...]}`), and `with: {Mod, :fun}` for custom
  `fun(ids, context) :: %{id => value}` loaders. Multiple enrich decls that
  share the same loader are coalesced into one call.

  Computed fields are built in Elixir from the declared fields they name in `from:`.
  Selecting one loads those fields; they are not filterable or sortable:

      fields [:id, :model_type, :json_attributes]

      field :kind, compute: &Kind.from_model_type(&1.model_type), from: [:model_type]

  Use them only for what SQL cannot express (casting through domain code, say);
  prefer `expr:` otherwise.
  """

  alias Dobro.Infra.Data.Query.Compiler

  defmacro __using__(_opts) do
    quote do
      import Dobro.Infra.Data.Query.Definition, only: [defquery: 2, defquery: 3]

      Module.register_attribute(__MODULE__, :dobro_read_queries, accumulate: true)
      @before_compile Dobro.Infra.Data.Query.Definition
    end
  end

  defmacro __before_compile__(_env) do
    quote do
      @doc false
      # Repo function name => query module, for tooling such as
      # `Dobro.Testing.QueryCoverage`. A query with `as: false` is listed under
      # its default name: the hand-written function of that name wraps it.
      def __queries__, do: Map.new(@dobro_read_queries)
    end
  end

  @doc """
  Defines a named query on the read repository.

  Creates a nested module (e.g. `GetCategory`) with `__spec__/0`, and a repo
  function named from the module (`get_category/1`, or `category_exists?/1` for
  `:exists`) unless `:as` overrides or disables it.

  The `do` block is optional when the query needs no field/join/query
  declarations — for example a default `:exists` check against the repo schema:

      defquery OfficeExistsForTenant, type: :exists
  """
  defmacro defquery(name, opts, do: block) when is_list(opts) do
    expand_defquery(name, opts, block, __CALLER__)
  end

  defmacro defquery(name, opts) when is_list(opts) do
    cond do
      Keyword.has_key?(opts, :do) ->
        raise ArgumentError,
              "defquery requires a :type option, e.g. defquery MyQuery, type: :list do"

      Keyword.has_key?(opts, :type) ->
        expand_defquery(name, opts, nil, __CALLER__)

      true ->
        raise ArgumentError,
              "defquery requires a :type option, e.g. defquery MyQuery, type: :exists"
    end
  end

  defp expand_defquery(name, opts, block, env) do
    repo = env.module
    opts = merge_query_opts(repo, opts)
    type = Keyword.fetch!(opts, :type)
    query_module = query_module_name(repo, name)
    query_name = query_module |> Module.split() |> List.last() |> String.to_atom()
    function_name = resolve_as(opts, query_name, type)

    ensure_schema_compiled!(env)

    {spec, query_ast, expr_defs} = Compiler.compile(type, query_name, opts, block, env)
    spec = %{spec | module: query_module}

    query_fn = Compiler.query_function_name(query_name)

    query_def =
      case query_ast do
        nil ->
          nil

        fun_ast ->
          quote do
            def unquote(query_fn)(args, context) do
              unquote(fun_ast).(args, context)
            end
          end
      end

    expr_defs_ast =
      Enum.map(expr_defs, fn {fun, expr_ast} ->
        quote do
          def unquote(fun)() do
            unquote(expr_ast)
          end
        end
      end)

    function_def =
      case function_name do
        nil ->
          nil

        name when is_atom(name) ->
          quote do
            def unquote(name)(args, context \\ nil) do
              run(unquote(query_module), args, context)
            end
          end
      end

    listed_as = function_name || default_as(query_name, type)

    quote location: :keep do
      @dobro_read_queries {unquote(listed_as), unquote(query_module)}

      defmodule unquote(query_module) do
        @moduledoc false

        @spec __spec__() :: Dobro.Infra.Data.Query.Spec.t()
        def __spec__, do: unquote(Macro.escape(spec))
      end

      unquote(query_def)
      unquote_splicing(expr_defs_ast)
      unquote(function_def)
    end
  end

  defp resolve_as(opts, query_name, type) do
    case Keyword.fetch(opts, :as) do
      :error -> default_as(query_name, type)
      {:ok, false} -> nil
      {:ok, nil} -> nil
      {:ok, name} when is_atom(name) -> name
    end
  end

  defp default_as(query_name, type) do
    base =
      query_name
      |> Atom.to_string()
      |> Macro.underscore()

    case type do
      :exists -> String.to_atom(base <> "?")
      _ -> String.to_atom(base)
    end
  end

  defp query_module_name(repo, {:__aliases__, _, parts}) do
    case parts do
      [single] when is_atom(single) -> Module.concat(repo, single)
      _ -> Module.concat(parts)
    end
  end

  defp query_module_name(repo, name) when is_atom(name), do: Module.concat(repo, name)

  defp ensure_schema_compiled!(env) do
    case Module.get_attribute(env.module, :read_repo_schema) do
      nil -> :ok
      schema -> Code.ensure_compiled!(schema)
    end
  end

  defp merge_query_opts(repo, opts) do
    defaults =
      case Module.get_attribute(repo, :read_repo_query_defaults) do
        nil -> []
        defaults when is_list(defaults) -> defaults
      end

    Enum.reduce(defaults, opts, fn {key, default}, acc ->
      if Keyword.has_key?(acc, key), do: acc, else: Keyword.put(acc, key, default)
    end)
  end
end
