defmodule Dobro.Infra.Data.Query.OneTest do
  use ExUnit.Case, async: true

  alias Dobro.Infra.Data.Query.One

  defmodule ChildSchema do
    use Ecto.Schema

    schema "dobro_test_children" do
      field :parent_id, :integer
      field :position, :integer
      field :name, :string
    end
  end

  defmodule ParentSchema do
    use Ecto.Schema

    schema "dobro_test_parents" do
      has_many :ordered_children, ChildSchema,
        foreign_key: :parent_id,
        preload_order: [asc: :position]

      has_many :children, ChildSchema, foreign_key: :parent_id
    end
  end

  defp rows_query(name) do
    assoc = ParentSchema.__schema__(:association, name)
    spec = %{name: name, schema: ChildSchema, fields: nil, preloads: []}
    One.has_rows_query(spec, assoc, 7, nil, nil)
  end

  describe "a parent's has-many rows" do
    test "come in the association's preload_order, as an Ecto preload's do" do
      query = rows_query(:ordered_children)

      assert [%{expr: [asc: {{:., _, [_, :position]}, _, _}]}] = query.order_bys
      assert inspect(query) =~ "where: c0.parent_id == ^7"
    end

    test "are unordered when the association names no order" do
      assert rows_query(:children).order_bys == []
    end
  end
end
