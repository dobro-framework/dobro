defmodule Dobro.Infra.Data.ReadRepo.SoftDeleteTest do
  use ExUnit.Case, async: true

  alias Dobro.Ecto.Test.Schemas.{CategorySchema, TemplateSchema}
  alias Dobro.Infra.Data.Query.Helpers

  defmodule Port do
    use Dobro.Spec.Port

    @callback get_template(map(), map()) :: {:ok, term()} | {:error, term()}
  end

  defmodule SoftDeletedRepo do
    use Dobro.Infra.Data.ReadRepo,
      port: Dobro.Infra.Data.ReadRepo.SoftDeleteTest.Port,
      schema: TemplateSchema,
      tenant_strategy: :none,
      soft_delete: [field: :deleted_at]

    defquery GetTemplate, type: :one do
      fields [:id, :name]
    end
  end

  defmodule PlainRepo do
    use Dobro.Infra.Data.ReadRepo,
      port: Dobro.Infra.Data.ReadRepo.SoftDeleteTest.Port,
      schema: TemplateSchema,
      tenant_strategy: :none

    defquery GetTemplate, type: :one do
      fields [:id, :name]
    end
  end

  test "a repo's queries start without soft-deleted rows" do
    queryable = Helpers.base_queryable(SoftDeletedRepo, %{schema: TemplateSchema})

    assert inspect(queryable) =~ "is_nil(t0.deleted_at)"
    assert inspect(SoftDeletedRepo.schema()) =~ "is_nil(t0.deleted_at)"
  end

  test "strategies and errors still get the schema module" do
    assert SoftDeletedRepo.__schema_module__() == TemplateSchema
  end

  test "a query on another schema starts from that schema" do
    assert Helpers.base_queryable(SoftDeletedRepo, %{schema: CategorySchema}) == CategorySchema
  end

  test "without soft_delete, queries start from the schema" do
    assert Helpers.base_queryable(PlainRepo, %{schema: TemplateSchema}) == TemplateSchema
    assert PlainRepo.schema() == TemplateSchema
  end
end
