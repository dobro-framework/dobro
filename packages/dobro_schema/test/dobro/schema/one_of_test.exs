defmodule Dobro.Schema.OneOfTest do
  use ExUnit.Case, async: true
  import Dobro.Schema.OneOf, only: [defoneof: 3]

  defmodule Leaf do
    defstruct [:name]

    def new(%{} = input), do: {:ok, struct(__MODULE__, Map.take(input, [:name]))}
    def load(%{} = input), do: new(input)
  end

  defmodule Group do
    defstruct [:label]

    def new(%{} = input), do: {:ok, struct(__MODULE__, Map.take(input, [:label]))}
    def load(%{} = input), do: new(input)
  end

  defoneof SampleNode, types: [Leaf, Group] do
    def discr(%Leaf{}), do: Leaf
    def discr(%Group{}), do: Group
    def discr(%{label: _}), do: Group
    def discr(%{"label" => _}), do: Group
    def discr(_), do: Leaf
  end

  test "defoneof builds a OneOf module with resolve_type/1" do
    assert Dobro.Schema.OneOf.one_of?(SampleNode)
    assert SampleNode.__one_of_types__() == [Leaf, Group]
    assert SampleNode.resolve_type(%{name: "a"}) == Leaf
    assert SampleNode.resolve_type(%{label: "g"}) == Group
    assert SampleNode.resolve_type(%Leaf{name: "a"}) == Leaf
  end

  test "member_key uses underscored leaf module name" do
    assert Dobro.Schema.OneOf.member_key(Group) == :group
    assert Dobro.Schema.OneOf.keyed_variants(SampleNode) == [leaf: Leaf, group: Group]
  end

  describe "shared fields" do
    defmodule Coffin do
      use Dobro.Schema

      schema do
        field :id, :uuid
        field :notes, :string
        field :size, :integer
      end
    end

    defmodule Flowers do
      use Dobro.Schema

      schema do
        field :id, :uuid
        field :notes, :string
        field :family_only, :boolean
      end
    end

    defoneof Provision, types: [Coffin, Flowers], shared: [:id, :notes] do
      def discr(%{size: _}), do: Coffin
      def discr(_), do: Flowers
    end

    test "names the fields every member declares, with their schema" do
      assert Provision.__one_of_shared__() == [:id, :notes]

      assert [{:id, {:uuid, _}}, {:notes, {:string, _}}] =
               Dobro.Schema.OneOf.shared_schema(Provision)
    end

    test "a oneof without them shares nothing" do
      assert SampleNode.__one_of_shared__() == []
      assert Dobro.Schema.OneOf.shared_schema(SampleNode) == []
    end

    test "refuses a shared field a member does not declare" do
      assert_raise ArgumentError, ~r/its member .*Flowers does not declare/, fn ->
        defoneof MissingShared, types: [Coffin, Flowers], shared: [:size] do
          def discr(_), do: Coffin
        end
      end
    end

    test "refuses a shared field the members declare with different types" do
      defmodule OtherFlowers do
        use Dobro.Schema

        schema do
          field :id, :id
          field :notes, :string
        end
      end

      assert_raise ArgumentError, ~r/declare with different types/, fn ->
        defoneof MixedShared, types: [Coffin, OtherFlowers], shared: [:id] do
          def discr(_), do: Coffin
        end
      end
    end
  end
end
