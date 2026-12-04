defmodule Dobro.Infra.Data.Query.DefinitionTest do
  use ExUnit.Case, async: true

  alias Dobro.Ecto.Test.CategoryReadRepo
  alias Dobro.Ecto.Test.CategoryReadRepo.{GetCategory, ListCategories}
  alias Dobro.Infra.Data.ReadRepo

  test "compiles query modules with specs" do
    assert %Dobro.Infra.Data.Query.Spec{
             type: :one,
             preloads: preloads,
             joins: joins,
             fields: one_fields
           } =
             GetCategory.__spec__()

    assert is_list(preloads)
    assert joins == []
    assert Map.has_key?(one_fields, :id)
    assert Map.has_key?(one_fields, :name)

    list_spec = ListCategories.__spec__()
    assert list_spec.type == :list
    assert list_spec.root_binding == :category
    assert list_spec.query == {CategoryReadRepo, :__query_ListCategories__, 2}
    assert MapSet.equal?(list_spec.filterable, MapSet.new([:name]))
    assert MapSet.equal?(list_spec.sortable, MapSet.new([:name]))
    assert Map.has_key?(list_spec.fields, :name)
  end

  defmodule DefaultQueryablePort do
    use Dobro.Spec.Port
    @callback list_items(map(), term()) :: {:ok, term()} | {:error, term()}
  end

  defmodule DefaultQueryableRepo do
    use Dobro.Infra.Data.ReadRepo,
      port: Dobro.Infra.Data.Query.DefinitionTest.DefaultQueryablePort,
      schema: Dobro.Ecto.Test.Schemas.CategorySchema,
      tenant_strategy: :none

    defquery ListItems, type: :list do
      field(:id, filterable: true, sortable: true)
      field(:name)
      field(:identifier, filterable: false)

      join :tenant, type: :left do
        field(:tenant_name, :name, sortable: true)
      end

      field(:value, filterable: false, sortable: false)
    end
  end

  test "declared fields default to filterable and sortable" do
    spec = DefaultQueryableRepo.ListItems.__spec__()
    assert MapSet.member?(spec.filterable, :id)
    assert MapSet.member?(spec.filterable, :name)
    assert MapSet.member?(spec.filterable, :tenant_name)
    refute MapSet.member?(spec.filterable, :identifier)
    refute MapSet.member?(spec.filterable, :value)
    assert MapSet.member?(spec.sortable, :id)
    assert MapSet.member?(spec.sortable, :name)
    assert MapSet.member?(spec.sortable, :tenant_name)
    assert MapSet.member?(spec.sortable, :identifier)
    refute MapSet.member?(spec.sortable, :value)
  end

  defmodule NoBlockExistsPort do
    use Dobro.Spec.Port
    @callback item_exists?(map(), term()) :: boolean()
  end

  defmodule NoBlockExistsRepo do
    use Dobro.Infra.Data.ReadRepo,
      port: Dobro.Infra.Data.Query.DefinitionTest.NoBlockExistsPort,
      schema: Dobro.Ecto.Test.Schemas.CategorySchema,
      tenant_strategy: :none

    defquery(ItemExists, type: :exists)
  end

  test "allows defquery without a do block" do
    assert %Dobro.Infra.Data.Query.Spec{type: :exists} = NoBlockExistsRepo.ItemExists.__spec__()
  end

  defmodule FacetPort do
    use Dobro.Spec.Port
    @callback get_category_facet_values(map(), term()) :: {:ok, [String.t()]} | {:error, term()}
  end

  defmodule FacetRepo do
    import Ecto.Query

    use Dobro.Infra.Data.ReadRepo,
      port: Dobro.Infra.Data.Query.DefinitionTest.FacetPort,
      schema: Dobro.Ecto.Test.Schemas.CategorySchema,
      tenant_strategy: :none

    defquery GetCategoryFacetValues,
      type: :facet,
      as: :get_category_facet_values,
      facets: [:name, :status] do
      filterable([:status, :tenant_id])

      query(fn _args, _ctx ->
        from(c in schema(), as: :category)
      end)
    end
  end

  test "compiles facet queries with facets allow-list and filterable columns" do
    spec = FacetRepo.GetCategoryFacetValues.__spec__()

    assert spec.type == :facet
    assert MapSet.equal?(spec.facets, MapSet.new([:name, :status]))
    assert MapSet.equal?(spec.filterable, MapSet.new([:status, :tenant_id]))
    assert Map.has_key?(spec.fields, :name)
    assert Map.has_key?(spec.fields, :status)
    assert Map.has_key?(spec.fields, :tenant_id)
    assert spec.query == {FacetRepo, :__query_GetCategoryFacetValues__, 2}
    assert function_exported?(FacetRepo, :get_category_facet_values, 1)
  end

  test "defaults repo function name from the query module" do
    Code.ensure_loaded!(CategoryReadRepo)
    Code.ensure_loaded!(NoBlockExistsRepo)

    assert function_exported?(CategoryReadRepo, :list_categories, 1)
    assert function_exported?(CategoryReadRepo, :get_category, 1)
    assert function_exported?(NoBlockExistsRepo, :item_exists?, 1)
  end

  defmodule EnrichPort do
    use Dobro.Spec.Port
    @callback get_item(map(), term()) :: {:ok, term()} | {:error, term()}
  end

  defmodule EnrichLoader do
    def load(_ids, _context), do: %{}
  end

  defmodule EnrichRepo do
    use Dobro.Infra.Data.ReadRepo,
      port: Dobro.Infra.Data.Query.DefinitionTest.EnrichPort,
      schema: Dobro.Ecto.Test.Schemas.CategorySchema,
      tenant_strategy: :none

    defquery GetItem, type: :one do
      fields([:id, :name])

      enrich(:tenant,
        key: :id,
        into: :option,
        with: {Dobro.Infra.Data.Query.DefinitionTest.EnrichLoader, :load}
      )
    end

    defquery GetOwnOption, type: :one do
      fields([:id, :tenant_id])

      enrich(
        key: :tenant_id,
        into: :tenant,
        with: {Dobro.Infra.Data.Query.DefinitionTest.EnrichLoader, :load}
      )
    end

    defquery GetApiOption, type: :one do
      fields([:id, :tenant_id])

      enrich(key: :tenant_id, into: :tenant, api: {Some.Ports.TenantsApi, :list_tenant_options})
    end

    defquery GetItems, type: :one do
      fields([:id, :name])

      enrich([:provisions, [:line, :lines], :amount],
        key: :product_service_id,
        into: :product_service,
        with: {Dobro.Infra.Data.Query.DefinitionTest.EnrichLoader, :load}
      )
    end
  end

  test "compiles enrich decls onto the query spec" do
    assert [
             %{
               path: [:tenant],
               key: :id,
               into: :option,
               with: {EnrichLoader, :load}
             }
           ] = EnrichRepo.GetItem.__spec__().enriches
  end

  test "compiles a key on the read's own row: no path" do
    assert [%{path: [], key: :tenant_id, into: :tenant}] =
             EnrichRepo.GetOwnOption.__spec__().enriches
  end

  test "compiles an api: loader onto the owner's port and route" do
    assert [
             %{
               path: [],
               key: :tenant_id,
               with: {:api, Some.Ports.TenantsApi, :list_tenant_options}
             }
           ] =
             EnrichRepo.GetApiOption.__spec__().enriches
  end

  test "compiles a path step naming several fields" do
    assert [%{path: [:provisions, [:line, :lines], :amount], key: :product_service_id}] =
             EnrichRepo.GetItems.__spec__().enriches
  end

  defmodule ComputedPort do
    use Dobro.Spec.Port
    @callback get_item(map(), term()) :: {:ok, term()} | {:error, term()}
  end

  defmodule ComputedRepo do
    use Dobro.Infra.Data.ReadRepo,
      port: Dobro.Infra.Data.Query.DefinitionTest.ComputedPort,
      schema: Dobro.Ecto.Test.Schemas.CategorySchema,
      tenant_strategy: :none

    defquery GetItem, type: :one do
      fields([:id, :name])

      field(:shout, compute: &String.upcase(&1.name), from: [:name])
      field(:tag, compute: &("#" <> &1.identifier), from: [:identifier])
    end
  end

  defp compile_repo!(block) do
    Code.compile_quoted(
      quote do
        defmodule unquote(Module.concat(__MODULE__, "Bad#{System.unique_integer([:positive])}")) do
          use Dobro.Infra.Data.ReadRepo,
            port: Dobro.Infra.Data.Query.DefinitionTest.ComputedPort,
            schema: Dobro.Ecto.Test.Schemas.CategorySchema,
            tenant_strategy: :none

          unquote(block)
        end
      end
    )
  end

  test "a list query cannot preload" do
    assert_raise ArgumentError, ~r/declares a preload, which lists do not run/, fn ->
      compile_repo!(
        quote do
          defquery ListItems, type: :list do
            fields([:id])
            preload(:tenant, Dobro.Ecto.Test.Schemas.TenantSchema, fields: [:id, :name])
          end
        end
      )
    end
  end

  defmodule TypedExprRepo do
    use Dobro.Infra.Data.ReadRepo,
      port: Dobro.Infra.Data.Query.DefinitionTest.ComputedPort,
      schema: Dobro.Ecto.Test.Schemas.CategorySchema,
      tenant_strategy: :none

    defquery ListItems, type: :list do
      fields([:id])

      field(:named,
        type: :boolean,
        expr: dynamic([category: c], fragment("? IS NOT NULL", c.name))
      )
    end
  end

  test "an expr field's type: is kept for casting filter values" do
    assert %{named: :boolean} = TypedExprRepo.ListItems.__spec__().types
  end

  describe "computed fields" do
    alias Dobro.App.Selection
    alias Dobro.Infra.Data.Query.{Computed, Helpers}

    test "compile onto the spec, not as SQL fields" do
      spec = ComputedRepo.GetItem.__spec__()

      assert %{shout: %{compute: {ComputedRepo, fun}, from: [:name], hidden: []}} = spec.computed
      refute Map.has_key?(spec.fields, :shout)
      refute MapSet.member?(spec.filterable, :shout)
      assert is_function(apply(ComputedRepo, fun, []), 1)
    end

    test "selecting one loads what it is built from, including undeclared columns" do
      spec = ComputedRepo.GetItem.__spec__()

      assert %{tag: %{hidden: [:identifier]}} = spec.computed
      refute Map.has_key?(spec.fields, :identifier)

      needed = Helpers.needed_fields(spec, %Selection{fields: MapSet.new([:id, :tag])}, nil)
      assert :identifier in needed
      refute :name in needed

      assert Helpers.selection_covered_by_spec?(%Selection{fields: MapSet.new([:tag])}, spec)
    end

    test "are computed when selected, and undeclared inputs are not returned" do
      spec = ComputedRepo.GetItem.__spec__()
      row = %{id: 1, name: "docs", identifier: "dx"}
      context = &struct(Dobro.App.ExecutionContext, selection: %Selection{fields: MapSet.new(&1)})

      assert %{shout: "DOCS", tag: "#dx"} = result = Computed.run(row, spec, nil)
      refute Map.has_key?(result, :identifier)

      assert %{shout: "DOCS"} = Computed.run(row, spec, context.([:shout]))
      refute Map.has_key?(Computed.run(row, spec, context.([:id])), :shout)
    end

    test "must read declared fields or schema columns" do
      assert_raise ArgumentError,
                   ~r/reads :missing, which is neither a declared field nor a column/,
                   fn ->
                     compile_repo!(
                       quote do
                         defquery GetItem, type: :one do
                           fields([:id])
                           field(:shout, compute: &String.upcase(&1.missing), from: [:missing])
                         end
                       end
                     )
                   end
    end

    test "cannot be filterable or sortable" do
      assert_raise ArgumentError, ~r/cannot be filterable or sortable; use expr:/, fn ->
        compile_repo!(
          quote do
            defquery ListItems, type: :list do
              fields([:id, :name])
              field(:shout, compute: &String.upcase(&1.name), from: [:name], sortable: true)
            end
          end
        )
      end

      assert_raise ArgumentError, ~r/:shout cannot be filtered or sorted; use expr:/, fn ->
        compile_repo!(
          quote do
            defquery ListItems, type: :list, default_order: [asc: :shout] do
              fields([:id, :name])
              field(:shout, compute: &String.upcase(&1.name), from: [:name])
            end
          end
        )
      end

      assert_raise ArgumentError, ~r/:shout cannot be filtered or sorted; use expr:/, fn ->
        compile_repo!(
          quote do
            defquery ListItems, type: :list do
              fields([:id, :name])
              field(:shout, compute: &String.upcase(&1.name), from: [:name])
              filterable([:name, :shout])
            end
          end
        )
      end
    end
  end

  defmodule AsOverridePort do
    use Dobro.Spec.Port
    @callback custom_list(map(), term()) :: {:ok, term()} | {:error, term()}
  end

  defmodule AsOverrideRepo do
    use Dobro.Infra.Data.ReadRepo,
      port: Dobro.Infra.Data.Query.DefinitionTest.AsOverridePort,
      schema: Dobro.Ecto.Test.Schemas.CategorySchema,
      tenant_strategy: :none

    defquery ListItems, type: :list, as: :custom_list do
      fields([:id, :name])
    end

    defquery HiddenList, type: :list, as: false do
      fields([:id])
    end
  end

  test "allows overriding or disabling the default repo function name" do
    assert function_exported?(AsOverrideRepo, :custom_list, 1)
    refute function_exported?(AsOverrideRepo, :list_items, 1)
    refute function_exported?(AsOverrideRepo, :hidden_list, 1)
  end

  test "reads query defaults from use ReadRepo options" do
    assert ReadRepo.query_defaults(query_defaults: [owners: [:tenant]]) ==
             [owners: [:tenant]]

    assert ReadRepo.query_defaults([]) == []
  end

  describe "repo query defaults" do
    defmodule DefaultsTestPort do
      use Dobro.Spec.Port

      @callback default_query(map(), term()) :: {:ok, term()} | {:error, term()}
      @callback override_query(map(), term()) :: {:ok, term()} | {:error, term()}
    end

    defmodule DefaultsTestRepo do
      use Dobro.Infra.Data.ReadRepo,
        port: DefaultsTestPort,
        schema: Dobro.Ecto.Test.Schemas.CategorySchema,
        tenant_strategy: :none,
        query_defaults: [owners: [:tenant]]

      defquery DefaultQuery, type: :one do
        fields([:id, :name, :identifier, :tenant_id])
      end

      defquery OverrideQuery, type: :one, owners: [:tenant, :global] do
        fields([:id, :name, :identifier, :tenant_id])
      end
    end

    test "applies repo defaults to defquery specs" do
      assert DefaultsTestRepo.__query_defaults__() == [owners: [:tenant]]
      assert DefaultsTestRepo.DefaultQuery.__spec__().owners == [:tenant]
    end

    test "allows per-query override of repo defaults" do
      assert DefaultsTestRepo.OverrideQuery.__spec__().owners == [:tenant, :global]
    end
  end
end
