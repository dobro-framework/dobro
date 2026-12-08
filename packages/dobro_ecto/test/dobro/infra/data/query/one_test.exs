defmodule Dobro.Infra.Data.Query.OneTest do
  use ExUnit.Case, async: true

  alias Dobro.Infra.Data.Query.One

  defmodule ChildSchema do
    use Ecto.Schema

    schema "dobro_test_children" do
      field :parent_id, :integer
      field :parent_type, :string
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

      has_many :typed_children, ChildSchema,
        foreign_key: :parent_id,
        where: [parent_type: "Parent", name: {:not, nil}]

      has_many :listed_children, ChildSchema,
        foreign_key: :parent_id,
        where: [parent_type: {:in, ["Parent", "Other"]}, position: nil]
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

    test "are only those the association's where admits, as an Ecto preload's are" do
      query = inspect(rows_query(:typed_children))

      assert query =~ "c0.parent_id == ^7"
      assert query =~ ~s(c0.parent_type == ^"Parent")
      assert query =~ "not is_nil(c0.name)"
    end

    test "take where's in-lists and nils" do
      query = inspect(rows_query(:listed_children))

      assert query =~ ~s(c0.parent_type in ^["Parent", "Other"])
      assert query =~ "is_nil(c0.position)"
    end

    test "are not filtered when the association has no where" do
      refute inspect(rows_query(:children)) =~ "parent_type"
    end
  end
end
