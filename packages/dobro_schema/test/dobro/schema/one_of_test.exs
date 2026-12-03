defmodule Dobro.Schema.OneOfTest do
  use ExUnit.Case, async: true
  import Dobro.Schema.OneOf, only: [defoneof: 2, defoneof: 3]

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
    use Dobro.Enum

    defenum Kind do
      value :coffin
      value :flowers
    end

    defmodule Shared do
      use Dobro.Contract

      # Declared before its members, which are its siblings: each is named by
      # its last name and receives the shared fields.
      defoneof Provision,
        tag: :kind,
        types: [coffin: Coffin, flowers: Flowers] do
        shared do
          field :id, :uuid
          field :kind, Dobro.Schema.OneOfTest.Kind, immutable: true
          field :notes, :string, trim: true
        end
      end

      defcontract Coffin, implements: Provision do
        field :size, :integer
      end

      defcontract Flowers, implements: Provision do
        field :family_only, :boolean
      end

      # Extends a member while the host expands, before the oneof compiles.
      defschema BigCoffin, extends: Coffin
    end

    alias Shared.{BigCoffin, Coffin, Flowers, Provision}

    test "declares the shared fields once, typed, in order" do
      assert [
               {:id, {:uuid, []}},
               {:kind, {Kind, [immutable: true]}},
               {:notes, {:string, [trim: true]}}
             ] = Dobro.Schema.OneOf.shared_schema(Provision)
    end

    test "a member receives them, with their options and its tag as the default" do
      assert {:string, [trim: true]} = Coffin.__schema__(:notes)
      assert {Kind, opts} = Coffin.__schema__(:kind)
      assert opts[:immutable]
      assert opts[:default] == :coffin
      assert struct(Flowers).kind == :flowers
      assert Coffin.__implements__() == [Provision]
    end

    test "a member casts and trims the shared fields" do
      assert {:ok, %Coffin{kind: :coffin, notes: "x", size: 2}} =
               Coffin.new(%{notes: " x ", size: 2})
    end

    test "a schema extending a member before the host compiles has them too" do
      assert {:string, [trim: true]} = BigCoffin.__schema__(:notes)
      assert {:integer, _} = BigCoffin.__schema__(:size)
    end

    test "discr/1 reads the tag from an atom or string key, as an atom or its name" do
      assert Provision.discr(%{kind: :coffin}) == Coffin
      assert Provision.discr(%{"kind" => "flowers"}) == Flowers
      assert Provision.discr(%Flowers{}) == Flowers
      assert Provision.discr(%{kind: :wreath}) == nil
      assert Provision.discr(%{}) == nil
    end

    test "resolve/1 is the member for a tag" do
      assert Provision.resolve(:coffin) == Coffin
      assert Provision.resolve("flowers") == Flowers
      assert Provision.resolve("wreath") == nil
      assert Provision.resolve(nil) == nil
      assert Provision.__one_of_types__() == [Coffin, Flowers]
      assert Provision.__one_of_tags__() == [coffin: Coffin, flowers: Flowers]
    end

    test "a oneof without them shares nothing, and its members need not implement it" do
      assert SampleNode.__one_of_shared__() == []
      assert Dobro.Schema.OneOf.shared_schema(SampleNode) == []
      assert Dobro.Schema.OneOf.check_members!(SampleNode) == :ok
    end

    test "every member of a oneof with shared fields must implement it" do
      assert Dobro.Schema.OneOf.check_members!(Provision) == :ok

      defmodule Lone do
        use Dobro.Schema

        schema do
          field :id, :uuid
        end
      end

      # Checked once the module is verified: at once for one defined at runtime.
      assert_raise ArgumentError, ~r/Lone is a member of .*, but does not implement it/, fn ->
        defmodule Unimplemented do
          use Dobro.Schema.OneOf, types: [Lone]

          shared do
            field :id, :uuid
          end
        end
      end
    end

    test "refuses a member that declares a shared field again" do
      assert_raise ArgumentError, ~r/declares :notes, which it receives/, fn ->
        defmodule Redeclared do
          use Dobro.Contract

          defoneof Note, types: [Item] do
            shared do
              field :notes, :string
            end
          end

          defcontract Item, implements: Note do
            field :notes, :string
          end
        end
      end
    end

    test "refuses a schema implementing a oneof that does not list it" do
      assert_raise ArgumentError, ~r/does not list it in its types/, fn ->
        defmodule Stranger do
          use Dobro.Schema

          schema implements: Dobro.Schema.OneOfTest.Shared.Provision do
            field :size, :integer
          end
        end
      end
    end

    test "refuses a tag without tagged members, or one that is not shared" do
      assert_raise ArgumentError, ~r/names its members by tag/, fn ->
        defoneof Untagged, types: [Leaf, Group], tag: :kind do
          shared do
            field :kind, :string
          end
        end
      end

      assert_raise ArgumentError, ~r/not one of its shared fields/, fn ->
        defoneof Unshared, types: [leaf: Leaf, group: Group], tag: :kind do
          shared do
            field :id, :uuid
          end
        end
      end
    end

    test "refuses a tag together with discr" do
      assert_raise ArgumentError, ~r/:tag or :discr, not both/, fn ->
        defoneof Both, types: [leaf: Leaf, group: Group], tag: :kind do
          def discr(_), do: Leaf
        end
      end
    end
  end

  describe "without tag or discr" do
    defoneof KeyedOnly, types: [Leaf, Group]

    test "only a keyed value names its member" do
      assert KeyedOnly.resolve_type(%{name: "a"}) == nil
      assert Dobro.Schema.OneOf.keyed_variants(KeyedOnly) == [leaf: Leaf, group: Group]
    end
  end
end
