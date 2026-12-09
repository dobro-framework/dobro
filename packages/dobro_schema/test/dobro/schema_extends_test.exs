defmodule Dobro.SchemaExtendsTest do
  use ExUnit.Case, async: true

  defmodule Sample do
    use Dobro.Schema

    defschema Fields do
      field :name, :string, required: true
      field :count, :integer, default: 0
    end

    defschema Create, extends: Fields

    defschema Update, extends: Fields do
      field :note, :string
      field :count, :integer, required: true
    end
  end

  test "child schema inherits parent fields" do
    assert :name in Sample.Create.__fields__()
    assert :count in Sample.Create.__fields__()
    assert {:ok, :string} = Sample.Create.type_for(:name)
  end

  test "child schema can add and override fields" do
    assert :note in Sample.Update.__fields__()

    {_type, opts} = Sample.Update.__schema__(:count)
    assert opts[:required] == true
  end

  defmodule Configured do
    use Dobro.Schema

    defschema Address do
      field :line1, :string, trim: true
      field :town, :string, trim: true
      field :postcode, :string, trim: true, validate: [{:min_length, 2}]
    end

    defschema Postable, extends: Address do
      configure [:line1, :town], required: true
      configure :postcode, required: true, validate: [{:format, "^[A-Z0-9 ]+$"}]
    end

    # Extends a configured schema before it is compiled: it receives the
    # configured fields, not the configure calls.
    defschema Stricter, extends: Postable do
      configure :town, validate: [{:min_length, 3}]
    end
  end

  defmodule ConfiguredLater do
    use Dobro.Schema

    # Extends a compiled schema.
    defschema Loose, extends: Dobro.SchemaExtendsTest.Configured.Postable do
      configure :line1, required: false
    end
  end

  test "configure merges options into inherited fields, keeping the rest" do
    {:string, line1} = Configured.Postable.__schema__(:line1)
    assert line1[:required] == true
    assert line1[:trim] == true

    {:string, postcode} = Configured.Postable.__schema__(:postcode)
    assert postcode[:required] == true
    assert postcode[:validate] == [{:format, "^[A-Z0-9 ]+$"}]

    assert Configured.Postable.__fields__() == Configured.Address.__fields__()
  end

  test "configure leaves the parent unchanged" do
    {:string, line1} = Configured.Address.__schema__(:line1)
    refute line1[:required]
  end

  test "a schema extending a configured one receives its configured fields" do
    {:string, town} = Configured.Stricter.__schema__(:town)
    assert town[:required] == true
    assert town[:validate] == [{:min_length, 3}]

    {:string, line1} = ConfiguredLater.Loose.__schema__(:line1)
    assert line1[:required] == false
    assert line1[:trim] == true
  end

  test "configure names only fields the schema inherits" do
    assert_raise ArgumentError, ~r/no field :missing to configure/, fn ->
      Code.compile_string("""
      defmodule Dobro.SchemaExtendsTest.UnknownField do
        use Dobro.Schema

        defschema Parent do
          field :name, :string
        end

        defschema Child, extends: Parent do
          configure :missing, required: true
        end
      end
      """)
    end

    assert_raise ArgumentError, ~r/no field :name to configure/, fn ->
      Code.compile_string("""
      defmodule Dobro.SchemaExtendsTest.Redeclared do
        use Dobro.Schema

        defschema Parent do
          field :name, :string
        end

        defschema Child, extends: Parent do
          field :name, :string, required: true
          configure :name, trim: true
        end
      end
      """)
    end
  end

  test "configure needs extends:" do
    assert_raise ArgumentError, ~r/use it in a schema with `extends:`/, fn ->
      Code.compile_string("""
      defmodule Dobro.SchemaExtendsTest.NoParent do
        use Dobro.Schema

        defschema Lone do
          field :name, :string
          configure :name, required: true
        end
      end
      """)
    end
  end
end
