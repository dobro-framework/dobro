defmodule Dobro.Domain.EntityNumberingTest do
  use ExUnit.Case, async: true

  alias Dobro.Domain.Entity

  @line_id "00000000-0000-7000-8000-000000000001"
  @parent_id "00000000-0000-7000-8000-000000000002"

  defmodule Part do
    use Dobro.Domain.Entity

    schema do
      field :id, :uuid
    end
  end

  defmodule Line do
    use Dobro.Domain.Entity

    schema do
      field :id, :uuid
      field :parts, list_of(Part), default: []
    end
  end

  # Owned elsewhere: an integer identity is never generated.
  defmodule Office do
    use Dobro.Domain.Entity

    schema do
      field :id, :id
    end
  end

  # Not an entity: no identity of its own.
  defmodule Value do
    use Dobro.Schema

    schema do
      field :label, :string
    end
  end

  defmodule Parent do
    use Dobro.Domain.Entity

    schema do
      field :id, :uuid
      field :line, Line
      field :lines, list_of(non_null(Line)), default: []
      field :office, Office
      field :value, Value
    end
  end

  defp parent(attrs) do
    struct(
      Parent,
      Map.merge(
        %{
          line: %Line{id: @line_id, parts: [%Part{}]},
          lines: [%Line{}, %Line{id: @line_id}],
          office: %Office{},
          value: %Value{label: "x"}
        },
        attrs
      )
    )
  end

  describe "numbered/1" do
    test "gives an id to the entity and each nested entity without one, at any depth" do
      numbered = Entity.numbered(parent(%{id: nil}))

      assert is_binary(numbered.id)
      assert numbered.line.id == @line_id
      assert [%Part{id: part_id}] = numbered.line.parts
      assert is_binary(part_id)
      assert [%Line{id: new_id}, %Line{id: @line_id}] = numbered.lines
      assert is_binary(new_id)
    end

    test "keeps the ids it has, and leaves integer identities and values without identity alone" do
      numbered = Entity.numbered(parent(%{id: @parent_id}))

      assert numbered.id == @parent_id
      assert numbered.office == %Office{}
      assert numbered.value == %Value{label: "x"}
    end

    test "passes nil through" do
      assert Entity.numbered(nil) == nil
      assert Entity.numbered(%Parent{line: nil}).line == nil
    end
  end

  describe "copied/1" do
    test "gives the entity and every nested entity a new id" do
      copied = Entity.copied(parent(%{id: @parent_id}))

      refute copied.id == @parent_id
      refute copied.line.id == @line_id
      assert Enum.all?(copied.lines, &(is_binary(&1.id) and &1.id != @line_id))
      assert copied.office == %Office{}
    end
  end
end
