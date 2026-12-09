defmodule Dobro.Infra.Data.Query.SpreadFieldTest do
  # A read repo's `mappings:` spread a value over columns, as the write repo's
  # do: a query declares the value as a field, and a `:one` query looks it up.
  use ExUnit.Case, async: false

  defmodule Port do
    use Dobro.Spec.Port
    @callback get_item(map(), term()) :: {:ok, term()} | {:error, term()}
  end

  defmodule Repo do
    use Dobro.Infra.Data.ReadRepo,
      port: Dobro.Infra.Data.Query.SpreadFieldTest.Port,
      schema: Dobro.Ecto.Test.Schemas.CategorySchema,
      tenant_strategy: :none,
      mappings: [fields: [label: {:spread, name: :name, identifier: :identifier}]]

    defquery GetItem, type: :one, id_field: :label do
      fields [:id, :label]
    end
  end

  # Stands in for the Ecto repo: hands the query to the test, and returns the
  # row the query selects.
  defmodule EctoRepo do
    def one(query, _opts) do
      send(self(), {:query, query})
      %{id: 1, name: "Acme", identifier: "acme"}
    end
  end

  setup do
    previous = Application.get_env(:dobro_ecto, :repo)
    Application.put_env(:dobro_ecto, :repo, EctoRepo)
    on_exit(fn -> Application.put_env(:dobro_ecto, :repo, previous) end)
  end

  test "the field is built from its columns, which are not returned" do
    spec = Repo.GetItem.__spec__()

    assert %{label: %{from: [:name, :identifier], hidden: [:name, :identifier]}} = spec.computed
    refute Map.has_key?(spec.fields, :label)
  end

  test "a :one query looks the field up by its columns, and returns it" do
    assert {:ok, %{id: 1, label: %{name: "Acme", identifier: "acme"}} = row} =
             Repo.get_item(%{label: %{name: "Acme", identifier: "acme"}})

    refute Map.has_key?(row, :name)

    assert_received {:query, query}
    wheres = Enum.map(query.wheres, &Macro.to_string(&1.expr))
    assert Enum.any?(wheres, &(&1 =~ "name"))
    assert Enum.any?(wheres, &(&1 =~ "identifier"))
  end
end
