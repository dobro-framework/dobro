defmodule Dobro.Infra.Data.WriteRepo do
  @moduledoc """
  This module provides a reusable repository implementation for managing the persistence of domain aggregates using Ecto schemas and mappers. It abstracts common CRUD operations and allows for easy integration with different domain models and database schemas.

  ## Usage

  Provide `aggregate`, `schema`, and optionally `tenant_strategy` — same atoms as
  `Dobro.Infra.Data.ReadRepo`:

  - `nil` / omit — no tenant handling (`NoTenantStrategy`)
  - `:tenant_id` — stamp `tenant_id` onto the changeset from write context
  - `:schema` — set Ecto repo `prefix` from write context

  `on_delete:` chooses what a delete event (`…Deleted`) does to the row:
  `:hard_delete` (default), `:event_only`, a built-in soft delete
  (`{DeleteStrategy.SoftDelete.DateTime, field: :deleted_at}`, `SoftDelete.Boolean`,
  `SoftDelete.Status`), or a custom strategy module. With a built-in soft
  delete the row stays, but it no longer loads (`get`, `get_by`, `first`, `all`
  return `not_found` or leave it out), as after a hard delete. A custom
  strategy does its own filtering.

  Prefer declarative `mappings:` for domain ↔ schema translation; use `mapper:`
  only when you need custom mapping logic that mappings cannot express.

  When using a custom `mapper:` with `has_many` associations, pass
  `preloads: [:assoc_name]` so get/save round-trips load child rows.

  Example with association mappings:

      defmodule MyApp.Users.Infra.Data.UserWriteRepo do
        use Dobro.Infra.Data.WriteRepo,
          aggregate: MyApp.Users.Domain.User,
          schema: MyApp.Users.Infra.Data.UserSchema,
          tenant_strategy: :schema,
          mappings: [
            associations: [
              # id-list ↔ join rows
              role_ids: {:role_links, :role_id},
              # list_of(Entity) ↔ has_many (attrs only; cast_assoc in schema)
              lines: :order_lines
            ]
          ]
      end

  Example with field mappings (embed / jsonb / renamed columns):

      use Dobro.Infra.Data.WriteRepo,
        aggregate: Office,
        schema: OfficeSchema,
        tenant_strategy: :schema,
        mappings: [
          fields: [
            abbreviation: {:in, :json_attributes},
            phone_number: {:in, :json_attributes},
            address: {:in, :json_attributes}
          ]
        ]

  Shared-schema (column) tenancy — tenant lives on the row, not the domain:

      use Dobro.Infra.Data.WriteRepo,
        aggregate: Case,
        schema: CaseSchema,
        tenant_strategy: :tenant_id

  `:mapper` and `:mappings` are mutually exclusive.
  """

  alias Dobro.Error
  alias Dobro.Infra.Data.WriteRepo.Definition
  alias Dobro.Infra.SchemaPrefix

  @doc """
  Field errors for a changeset that validation or the database refused, so a
  raw `Ecto.Changeset` (with the values it holds) never reaches a client.
  """
  @spec changeset_errors(Ecto.Changeset.t()) :: [Error.t()]
  def changeset_errors(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {_message, opts} = error ->
      {interpolate(error), opts}
    end)
    |> Enum.flat_map(fn
      # A field's own messages; a child's (a has_many row's) are a map each.
      {field, [{_message, _opts} | _] = messages} ->
        Enum.map(messages, fn {message, opts} ->
          Error.new(:invalid, path: field, description: message, context: constraint(opts))
        end)

      {field, _nested} ->
        [Error.new(:invalid, path: field)]
    end)
  end

  # A database constraint's kind (`unique`, `foreign`, …) and name, so a
  # caller can tell a refused insert from a bad value (the reason stays
  # `:invalid`). A natural-key create that loses a race retries on `unique`.
  defp constraint(opts) do
    case Keyword.get(opts, :constraint) do
      nil -> nil
      kind -> %{constraint: kind, constraint_name: Keyword.get(opts, :constraint_name)}
    end
  end

  defp interpolate({message, opts}) do
    Enum.reduce(opts, message, fn
      {key, value}, acc when is_binary(value) or is_number(value) or is_atom(value) ->
        String.replace(acc, "%{#{key}}", to_string(value))

      _, acc ->
        acc
    end)
  end

  defmodule Context do
    @moduledoc """
    Context for write operations
    """
    use TypedStruct

    alias Dobro.App.Auth.TenantContext

    typedstruct do
      field(:tenant, TenantContext.t())
    end

    def new(attrs) do
      struct(__MODULE__, attrs)
    end
  end

  defmodule UnitOfWork do
    @moduledoc """
    Unit of work for write operations
    """
    use TypedStruct

    typedstruct do
      field(:aggregate, term())
      field(:schema, term())
    end

    def new(attrs) do
      struct(__MODULE__, attrs)
    end
  end

  defmodule NoTenantStrategy do
    @moduledoc """
    Strategy for write repos that do not have a tenant — mirrors ReadRepo.NoTenantStrategy.
    """

    def repo_opts(%Context{}), do: {:ok, []}

    def scope(queryable, %Context{}), do: {:ok, queryable}

    def apply_to_changeset(changeset, %Context{}), do: {:ok, changeset}
  end

  defmodule TenantIdStrategy do
    @moduledoc """
    Strategy for write repos that store a tenant id column — mirrors ReadRepo.TenantIdStrategy.

    Each context writes only its own rows: a tenant context loads that tenant's
    rows, and a global context loads only global rows (`tenant_id` nil), so a
    tenant's row is changed only from inside that tenant. Reads are separate:
    a global read context still lists every tenant's rows.

    Stamps `tenant_id` onto a new row from write context so domain aggregates
    need not carry storage tenancy. An existing row keeps its owner.
    """

    alias Dobro.App.Auth.{GlobalContext, TenantContext}

    def repo_opts(%Context{}), do: {:ok, []}

    @doc "Restricts loads to the context's own rows, so another owner's id is not found."
    def scope(queryable, %Context{tenant: %GlobalContext{}}) do
      import Ecto.Query, only: [where: 3]

      {:ok, where(queryable, [row], is_nil(field(row, :tenant_id)))}
    end

    def scope(queryable, %Context{tenant: %TenantContext{id: tenant_id}})
        when not is_nil(tenant_id) do
      import Ecto.Query, only: [where: 3]

      {:ok, where(queryable, [row], field(row, :tenant_id) == ^tenant_id)}
    end

    def scope(_queryable, %Context{}), do: {:error, missing_tenant()}

    def apply_to_changeset(
          %Ecto.Changeset{data: %{__meta__: %{state: :loaded}}} = changeset,
          %Context{tenant: tenant}
        )
        when not is_nil(tenant) do
      {:ok, keep_owner(changeset)}
    end

    def apply_to_changeset(changeset, %Context{tenant: %GlobalContext{}}) do
      {:ok, stamp_tenant_id(changeset, nil)}
    end

    def apply_to_changeset(changeset, %Context{tenant: %TenantContext{id: tenant_id}})
        when not is_nil(tenant_id) do
      {:ok, stamp_tenant_id(changeset, tenant_id)}
    end

    def apply_to_changeset(_changeset, %Context{}), do: {:error, missing_tenant()}

    defp keep_owner(changeset) do
      changeset
      |> Ecto.Changeset.delete_change(:tenant_id)
      |> clear_field_error(:tenant_id)
    end

    # A global row has no owner: a table that requires one still refuses it.
    defp stamp_tenant_id(changeset, nil),
      do: Ecto.Changeset.put_change(changeset, :tenant_id, nil)

    defp stamp_tenant_id(changeset, tenant_id) do
      changeset
      |> Ecto.Changeset.put_change(:tenant_id, tenant_id)
      |> clear_field_error(:tenant_id)
    end

    # Domain aggregates do not carry tenant_id, so a schema that requires it
    # refused the mapped changeset. Clear that error once the context sets it.
    defp clear_field_error(%Ecto.Changeset{} = changeset, field) do
      errors = Keyword.delete(changeset.errors, field)
      %{changeset | errors: errors, valid?: errors == []}
    end

    defp missing_tenant do
      Error.new(:missing_tenant,
        description: "Tenant id is required for tenant_id write strategy"
      )
    end
  end

  defmodule SchemaStrategy do
    @moduledoc """
    Strategy for write repos that use a schema per tenant — mirrors ReadRepo.SchemaStrategy.
    """

    def repo_opts(%Context{} = context), do: SchemaPrefix.repo_opts(context)

    def scope(queryable, %Context{}), do: {:ok, queryable}

    def apply_to_changeset(changeset, %Context{}), do: {:ok, changeset}
  end

  defmacro __using__(opts) do
    aggregate_module = Keyword.fetch!(opts, :aggregate)

    delete_strategy =
      expand_delete_strategy(Keyword.get(opts, :on_delete, :hard_delete), __CALLER__)

    operations =
      Keyword.get(opts, :operations, [:insert, :update, :delete, :save, :all, :get, :get_by])

    transactional = Keyword.get(opts, :transactional, true)

    opts =
      opts
      |> Keyword.put(:on_delete, delete_strategy)
      |> Keyword.put(:repo_module, __CALLER__.module)

    quote location: :keep do
      use Dobro.Spec.Adapter,
        port: Dobro.Infra.Data.WriteRepo.Port,
        for: [aggregate: unquote(aggregate_module), operations: unquote(operations)]

      @doc """
      Whether this adapter participates in Postgres transactions.

      Not part of `WriteRepo.Port` (so Mox port mocks are unaffected). Remote/HTTP
      adapters should set `transactional: false` or define `transactional?/0` as
      false so `Dobro.App.Command.Commit` does not hold a DB connection across the
      network call. Defaults to true when the function is absent.
      """
      def transactional?, do: unquote(transactional)

      unquote(Definition.functions(opts))
    end
  end

  defp expand_delete_strategy({mod, strategy_opts}, env) when is_list(strategy_opts) do
    {Macro.expand(mod, env), strategy_opts}
  end

  defp expand_delete_strategy(strategy, _env), do: strategy

  defmodule PortDefinition do
    @moduledoc """
    Port definition helper for write operations
    """
    defmacro __using__(opts \\ []) do
      quote do
        @moduledoc """
        Port definition for write operations
        """
        use Dobro.Spec.Port, unquote(opts)
        alias Dobro.Infra.Data.WriteRepo.{Context, UnitOfWork}

        @callback get(integer(), Context.t()) :: {:ok, term()} | {:error, term()}
        @callback all(Context.t()) :: [term()]
        @callback save(term(), Context.t()) :: {:ok, term()} | {:error, term()}
        @callback insert(term(), Context.t()) :: {:ok, term()} | {:error, term()}
        @callback update(term(), Context.t()) :: {:ok, term()} | {:error, term()}
        @callback delete(term(), Context.t()) :: {:ok, term()} | {:error, term()}
      end
    end
  end

  defmodule Port do
    @moduledoc """
    Port for write operations
    Matches on the aggregate and operation
    """

    alias Dobro.Infra.Data.WriteRepo.Context

    use Dobro.Spec.Port,
      match: fn port_opts, adapter_opts ->
        port_aggregate = Keyword.get(port_opts, :aggregate)
        port_operations = Keyword.get(port_opts, :operations)
        aggregate = Keyword.get(adapter_opts, :aggregate)
        operation = Keyword.get(adapter_opts, :operation)

        port_aggregate == aggregate && operation in port_operations
      end

    @callback save(term(), Context.t()) :: {:ok, term()} | {:error, term()}
    @callback insert(term(), Context.t()) :: {:ok, term()} | {:error, term()}
    @callback update(term(), Context.t()) :: {:ok, term()} | {:error, term()}
    @callback delete(term(), Context.t()) :: {:ok, term()} | {:error, term()}
    @callback all(Context.t()) :: [term()]
    @callback first(Context.t()) :: {:ok, term()} | {:error, term()}
    @callback get(integer(), Context.t()) :: {:ok, term()} | {:error, term()}
    @callback get_by(map(), Context.t()) :: {:ok, term()} | {:error, term()}
  end
end
