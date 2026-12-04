defmodule Dobro.Infra.Data.WriteRepo.TenantStrategyTest do
  use ExUnit.Case, async: true

  alias Dobro.App.Auth.{GlobalContext, TenantContext}
  alias Dobro.Error
  alias Dobro.Infra.Data.WriteRepo
  alias Dobro.Infra.Data.WriteRepo.Context

  defmodule Item do
    defstruct [:id, :name, :version]

    def __schema__, do: [id: {:id, []}, name: {:string, []}, version: {:integer, []}]
    def __identity_fields__, do: [:id]
  end

  defmodule ItemSchema do
    use Ecto.Schema
    import Ecto.Changeset

    schema "items" do
      field(:name, :string)
      field(:tenant_id, :integer)
      field(:version, :integer, default: 0)
    end

    def changeset(struct, attrs) do
      struct
      |> cast(attrs, [:name, :tenant_id, :version])
      |> validate_required([:name])
    end
  end

  # A table that requires its owner, which the aggregate does not hold.
  defmodule OwnedItemSchema do
    use Ecto.Schema
    import Ecto.Changeset

    schema "owned_items" do
      field(:name, :string)
      field(:tenant_id, :integer)
      field(:version, :integer, default: 0)
    end

    def changeset(struct, attrs) do
      struct
      |> cast(attrs, [:name, :tenant_id, :version])
      |> validate_required([:name, :tenant_id])
    end
  end

  defmodule OwnedItemWriteRepo do
    use Dobro.Infra.Data.WriteRepo,
      aggregate: Dobro.Infra.Data.WriteRepo.TenantStrategyTest.Item,
      schema: Dobro.Infra.Data.WriteRepo.TenantStrategyTest.OwnedItemSchema,
      tenant_strategy: :tenant_id
  end

  defmodule NoTenantWriteRepo do
    use Dobro.Infra.Data.WriteRepo,
      aggregate: Item,
      schema: ItemSchema,
      tenant_strategy: :none
  end

  defmodule TenantIdWriteRepo do
    use Dobro.Infra.Data.WriteRepo,
      aggregate: Item,
      schema: ItemSchema,
      tenant_strategy: :tenant_id
  end

  defmodule SchemaWriteRepo do
    use Dobro.Infra.Data.WriteRepo,
      aggregate: Item,
      schema: ItemSchema,
      tenant_strategy: :schema
  end

  test "a repo must name its tenant strategy" do
    assert_raise ArgumentError, ~r/tenant_strategy is required/, fn ->
      Code.compile_quoted(
        quote do
          defmodule MissingStrategyWriteRepo do
            use Dobro.Infra.Data.WriteRepo,
              aggregate: Dobro.Infra.Data.WriteRepo.TenantStrategyTest.Item,
              schema: Dobro.Infra.Data.WriteRepo.TenantStrategyTest.ItemSchema
          end
        end
      )
    end
  end

  test "tenant_strategy atoms resolve to the same strategy names as ReadRepo" do
    assert NoTenantWriteRepo.strategy() == WriteRepo.NoTenantStrategy
    assert TenantIdWriteRepo.strategy() == WriteRepo.TenantIdStrategy
    assert SchemaWriteRepo.strategy() == WriteRepo.SchemaStrategy
  end

  test "TenantIdStrategy stamps tenant_id from write context" do
    changeset = ItemSchema.changeset(%ItemSchema{}, %{name: "a"})
    context = Context.new(tenant: TenantContext.new(%{id: 42, identifier: "acme"}))

    assert {:ok, stamped} = WriteRepo.TenantIdStrategy.apply_to_changeset(changeset, context)
    assert Ecto.Changeset.get_change(stamped, :tenant_id) == 42
  end

  test "TenantIdStrategy clears a prior tenant_id required error after stamping" do
    changeset =
      %ItemSchema{}
      |> ItemSchema.changeset(%{name: "a"})
      |> Map.put(:errors, tenant_id: {"can't be blank", [validation: :required]})
      |> Map.put(:valid?, false)

    context = Context.new(tenant: TenantContext.new(%{id: 7, identifier: "acme"}))

    assert {:ok, stamped} = WriteRepo.TenantIdStrategy.apply_to_changeset(changeset, context)
    assert stamped.valid?
    assert Ecto.Changeset.get_change(stamped, :tenant_id) == 7
    refute Keyword.has_key?(stamped.errors, :tenant_id)
  end

  test "a save stamps the owner before the schema checks it, so a schema may require one" do
    context = Context.new(tenant: TenantContext.new(%{id: 42, identifier: "acme"}))
    item = %Item{id: 1, name: "a", version: 1}

    assert {:ok, changeset} =
             OwnedItemWriteRepo.write_changeset(item, %OwnedItemSchema{}, context)

    assert Ecto.Changeset.get_change(changeset, :tenant_id) == 42
  end

  test "a save still refuses what the schema requires and the owner does not give" do
    tenant = Context.new(tenant: TenantContext.new(%{id: 42, identifier: "acme"}))
    global = Context.new(tenant: GlobalContext.new())

    assert {:error, %Error{reason: :changeset_errors, description: description}} =
             OwnedItemWriteRepo.write_changeset(
               %Item{id: 1, name: nil, version: 1},
               %OwnedItemSchema{},
               tenant
             )

    assert description =~ "name"
    refute description =~ "tenant_id"

    assert {:error, %Error{reason: :changeset_errors, description: description}} =
             OwnedItemWriteRepo.write_changeset(
               %Item{id: 1, name: "a", version: 1},
               %OwnedItemSchema{},
               global
             )

    assert description =~ "tenant_id"
  end

  test "TenantIdStrategy stamps a new row as global in a global context" do
    changeset = ItemSchema.changeset(%ItemSchema{}, %{name: "a", tenant_id: 9})
    context = Context.new(tenant: GlobalContext.new())

    assert {:ok, stamped} = WriteRepo.TenantIdStrategy.apply_to_changeset(changeset, context)
    assert Ecto.Changeset.fetch_field!(stamped, :tenant_id) == nil
  end

  test "TenantIdStrategy keeps an existing row's owner in a global context" do
    changeset =
      %ItemSchema{id: 1, name: "a", tenant_id: 42}
      |> Ecto.put_meta(state: :loaded)
      |> ItemSchema.changeset(%{name: "b", tenant_id: nil})

    context = Context.new(tenant: GlobalContext.new())

    assert {:ok, saved} = WriteRepo.TenantIdStrategy.apply_to_changeset(changeset, context)
    assert Ecto.Changeset.fetch_field!(saved, :tenant_id) == 42
    assert Ecto.Changeset.get_change(saved, :name) == "b"
  end

  test "TenantIdStrategy keeps an existing global row global in a tenant context" do
    changeset =
      %ItemSchema{id: 1, name: "a", tenant_id: nil}
      |> Ecto.put_meta(state: :loaded)
      |> ItemSchema.changeset(%{name: "b"})

    context = Context.new(tenant: TenantContext.new(%{id: 42, identifier: "acme"}))

    assert {:ok, saved} = WriteRepo.TenantIdStrategy.apply_to_changeset(changeset, context)
    assert Ecto.Changeset.fetch_field!(saved, :tenant_id) == nil
  end

  test "TenantIdStrategy errors when tenant id is missing" do
    changeset = ItemSchema.changeset(%ItemSchema{}, %{name: "a"})
    context = Context.new(tenant: nil)

    assert {:error, %Error{reason: :missing_tenant}} =
             WriteRepo.TenantIdStrategy.apply_to_changeset(changeset, context)
  end

  test "TenantIdStrategy scopes loads to the context tenant" do
    context = Context.new(tenant: TenantContext.new(%{id: 42, identifier: "acme"}))

    assert {:ok, query} = WriteRepo.TenantIdStrategy.scope(ItemSchema, context)
    assert [%{expr: expr, params: [{42, _}]}] = query.wheres
    assert Macro.to_string(expr) =~ "tenant_id"
  end

  test "TenantIdStrategy scopes loads in a global context to global rows" do
    context = Context.new(tenant: GlobalContext.new())

    assert {:ok, query} = WriteRepo.TenantIdStrategy.scope(ItemSchema, context)
    assert [%{expr: expr, params: []}] = query.wheres
    assert Macro.to_string(expr) =~ "is_nil"
    assert Macro.to_string(expr) =~ "tenant_id"
  end

  test "TenantIdStrategy refuses to load without a tenant" do
    assert {:error, %Error{reason: :missing_tenant}} =
             WriteRepo.TenantIdStrategy.scope(ItemSchema, Context.new(tenant: nil))
  end

  test "SchemaStrategy and NoTenantStrategy load without a tenant filter" do
    context = Context.new(tenant: TenantContext.new(%{id: 1, identifier: "acme"}))

    assert {:ok, ItemSchema} = WriteRepo.NoTenantStrategy.scope(ItemSchema, context)
    assert {:ok, ItemSchema} = WriteRepo.SchemaStrategy.scope(ItemSchema, context)
  end

  test "SchemaStrategy and NoTenantStrategy leave the changeset unchanged" do
    changeset = ItemSchema.changeset(%ItemSchema{}, %{name: "a"})
    context = Context.new(tenant: TenantContext.new(%{id: 1, identifier: "acme"}))

    assert {:ok, ^changeset} = WriteRepo.NoTenantStrategy.apply_to_changeset(changeset, context)
    assert {:ok, ^changeset} = WriteRepo.SchemaStrategy.apply_to_changeset(changeset, context)
  end
end
