defmodule Dobro.Infra.Data.WriteRepo.Definition do
  @moduledoc """
  Generates write-repository CRUD functions for an aggregate and schema pair.
  """

  alias Dobro.Error
  alias Dobro.Infra.Data.WriteRepo
  alias Dobro.Infra.Data.WriteRepo.DeleteStrategy
  alias Dobro.Infra.Data.WriteRepo.Mappings
  alias Dobro.Infra.Data.WriteRepo.{Context, UnitOfWork}
  alias Dobro.Infra.Repo

  @doc "Returns quoted write-repo functions for the given `opts`."
  def functions(opts) do
    {strategy_module, strategy_opts} =
      DeleteStrategy.resolve(Keyword.get(opts, :on_delete, :hard_delete))

    repo_module = Keyword.fetch!(opts, :repo_module)
    {mapper_setup_ast, preloads} = Mappings.resolve(opts, repo_module)
    tenant_strategy_module = strategy_module_for(Keyword.get(opts, :tenant_strategy))

    quote do
      unquote(mapper_setup_ast)

      unquote(tenant_functions(tenant_strategy_module, {strategy_module, strategy_opts}))
      unquote(mapping_functions(opts))
      unquote(preload_functions(preloads))
      unquote(persistence_functions(opts))
      unquote(delete_function(strategy_module, strategy_opts))
      unquote(all_function(opts))
      unquote(first_function(opts))
      unquote(get_functions(opts))
    end
  end

  defp strategy_module_for(nil) do
    raise ArgumentError,
          "tenant_strategy is required: :tenant_id, :schema, or :none for a global table"
  end

  defp strategy_module_for(:none), do: WriteRepo.NoTenantStrategy
  defp strategy_module_for(:tenant_id), do: WriteRepo.TenantIdStrategy
  defp strategy_module_for(:schema), do: WriteRepo.SchemaStrategy

  defp strategy_module_for(strategy),
    do: raise("Invalid tenant strategy: #{inspect(strategy)}")

  defp tenant_functions(strategy_module, delete_strategy) do
    soft_delete =
      if Dobro.Infra.Data.ReadRepo.SoftDeleteFilter.soft_delete?(delete_strategy),
        do: delete_strategy

    quote do
      @doc "Tenant persistence strategy module (mirrors ReadRepo.strategy/0)."
      def strategy, do: unquote(strategy_module)

      defp repo_opts(%Context{} = context) do
        unquote(strategy_module).repo_opts(context)
      end

      # The tenant's rows, without soft-deleted ones: a deleted aggregate does
      # not load, as after a hard delete.
      defp scoped(queryable, %Context{} = context) do
        unquote(scoped_body(strategy_module, soft_delete))
      end

      defp apply_tenant_to_changeset(changeset, %Context{} = context) do
        unquote(strategy_module).apply_to_changeset(changeset, context)
      end
    end
  end

  defp scoped_body(strategy_module, nil) do
    quote do
      unquote(strategy_module).scope(queryable, context)
    end
  end

  defp scoped_body(strategy_module, soft_delete) do
    quote do
      with {:ok, queryable} <- unquote(strategy_module).scope(queryable, context) do
        {:ok,
         Dobro.Infra.Data.ReadRepo.SoftDeleteFilter.exclude_deleted(
           queryable,
           unquote(Macro.escape(soft_delete))
         )}
      end
    end
  end

  defp mapping_functions(opts) do
    schema_module = Keyword.fetch!(opts, :schema)
    aggregate_module = Keyword.fetch!(opts, :aggregate)

    quote do
      @doc """
      The changeset a save writes: the aggregate's fields, then the tenant
      strategy (which sets or keeps the owner), then the schema's validation,
      so a schema may require the owner the aggregate does not hold.
      """
      def write_changeset(%unquote(aggregate_module){} = aggregate, schema, %Context{} = context) do
        with {:ok, changeset} <-
               apply_tenant_to_changeset(changeset_from_domain(aggregate, schema), context) do
          checked_changeset(changeset)
        end
      end

      defp new_schema(aggregate) do
        identity_attrs =
          Enum.map(unquote(aggregate_module).__identity_fields__(), fn field ->
            {field, Map.get(aggregate, field)}
          end)

        struct(unquote(schema_module), identity_attrs)
      end

      def to_domain(schema) do
        to_domain(schema, unquote(aggregate_module))
      end

      defp to_unit_of_work(schema) do
        case to_domain(schema) do
          {:ok, aggregate} ->
            {:ok,
             UnitOfWork.new(%{
               schema: schema,
               aggregate: aggregate
             })}

          {:error, error} ->
            {:error, error}
        end
      end
    end
  end

  defp preload_functions([]) do
    quote do
      defp maybe_preload(nil, _opts), do: nil
      defp maybe_preload(schema, _opts), do: schema
    end
  end

  defp preload_functions(preloads) do
    quote do
      defp maybe_preload(nil, _opts), do: nil

      defp maybe_preload(schema, opts) do
        Repo.preload(schema, unquote(preloads), opts)
      end
    end
  end

  defp persistence_functions(_opts) do
    quote do
      def insert(%UnitOfWork{aggregate: aggregate}, %Context{} = context) do
        with {:ok, changeset} <- write_changeset(aggregate, new_schema(aggregate), context),
             {:ok, opts} <- repo_opts(context),
             {:ok, schema} <- Repo.insert(changeset, opts) do
          schema
          |> maybe_preload(opts)
          |> to_unit_of_work()
        else
          {:error, %Ecto.Changeset{} = cs} ->
            {:error, Dobro.Infra.Data.WriteRepo.changeset_errors(cs)}

          {:error, error} ->
            {:error, error}
        end
      end

      def update(
            %UnitOfWork{aggregate: aggregate, schema: schema},
            %Context{} = context
          ) do
        with {:ok, changeset} <- write_changeset(aggregate, schema, context),
             {:ok, opts} <- repo_opts(context) do
          occ? =
            Map.has_key?(schema, :version) and is_integer(schema.version) and
              is_integer(aggregate.version) and aggregate.version != schema.version

          changeset =
            if occ? do
              expected_version = schema.version

              changeset
              |> Ecto.Changeset.delete_change(:version)
              |> then(fn cs -> %{cs | data: Map.put(cs.data, :version, expected_version)} end)
              |> Ecto.Changeset.optimistic_lock(:version, fn _current -> aggregate.version end)
            else
              changeset
            end

          opts = if occ?, do: Keyword.put_new(opts, :stale_error_field, :version), else: opts

          case Repo.update(changeset, opts) do
            {:ok, %_{} = schema} ->
              schema
              |> maybe_preload(opts)
              |> to_unit_of_work()

            {:error, %Ecto.Changeset{} = cs} ->
              if stale_changeset?(cs) do
                {:error, concurrent_modification_error()}
              else
                {:error, Dobro.Infra.Data.WriteRepo.changeset_errors(cs)}
              end

            {:error, :stale} ->
              {:error, concurrent_modification_error()}

            {:error, error} ->
              {:error, error}
          end
        else
          other -> other
        end
      end

      defp stale_changeset?(%Ecto.Changeset{errors: errors}) do
        Enum.any?(errors, fn
          {:version, {_, opts}} -> Keyword.get(opts, :stale, false) == true
          _ -> false
        end)
      end

      defp concurrent_modification_error do
        Error.new(:concurrent_modification,
          description: "This record was changed by someone else. Please try again."
        )
      end

      def save(%UnitOfWork{} = unit_of_work, %Context{} = context) do
        operation =
          Dobro.Infra.Data.WriteRepo.Operation.resolve(unit_of_work, [])

        case operation do
          :insert -> insert(unit_of_work, context)
          _ -> update(unit_of_work, context)
        end
      end
    end
  end

  defp delete_function(strategy_module, strategy_opts) do
    quote do
      def delete(%UnitOfWork{} = unit_of_work, %Context{} = context) do
        with {:ok, repo_opts} <- repo_opts(context) do
          strategy_opts =
            unquote(Macro.escape(strategy_opts))
            |> Keyword.put(:repo_opts, repo_opts)

          unquote(strategy_module).delete(unit_of_work, context, strategy_opts)
        end
      end
    end
  end

  defp all_function(opts) do
    schema_module = Keyword.fetch!(opts, :schema)

    quote do
      def all(%Context{} = context) do
        with {:ok, opts} <- repo_opts(context),
             {:ok, queryable} <- scoped(unquote(schema_module), context) do
          # One preload query per association for the whole list.
          Repo.all(queryable, opts)
          |> maybe_preload(opts)
          |> Enum.map(&to_unit_of_work/1)
        end
      end
    end
  end

  defp first_function(opts) do
    schema_module = Keyword.fetch!(opts, :schema)

    quote do
      def first(%Context{} = context) do
        with {:ok, opts} <- repo_opts(context),
             {:ok, queryable} <- scoped(unquote(schema_module), context) do
          case Repo.one(queryable, opts) |> maybe_preload(opts) do
            nil -> {:error, Error.new(:not_found, context: {__MODULE__, :first})}
            schema -> to_unit_of_work(schema)
          end
        end
      end
    end
  end

  defp get_functions(opts) do
    schema_module = Keyword.fetch!(opts, :schema)
    field_mappings = Dobro.Infra.Data.Mappings.normalize(Keyword.get(opts, :mappings)).fields

    quote do
      def get(id, %Context{} = context) do
        with {:ok, opts} <- repo_opts(context),
             {:ok, queryable} <- scoped(unquote(schema_module), context) do
          case Repo.get(queryable, id, opts) |> maybe_preload(opts) do
            nil -> {:error, Error.new(:not_found, context: {__MODULE__, :get})}
            schema -> to_unit_of_work(schema)
          end
        end
      end

      # The identity names domain fields: look them up by the columns a save
      # writes them to (a value object's spread over its columns).
      def get_by(%{} = identity, %Context{} = context) do
        columns =
          Dobro.Infra.Data.Mappings.to_columns(identity, unquote(Macro.escape(field_mappings)))

        with {:ok, opts} <- repo_opts(context),
             {:ok, queryable} <- scoped(unquote(schema_module), context) do
          case Repo.get_by(queryable, columns, opts) |> maybe_preload(opts) do
            nil -> {:error, Error.new(:not_found, context: {__MODULE__, :get_by})}
            schema -> to_unit_of_work(schema)
          end
        end
      end
    end
  end
end
