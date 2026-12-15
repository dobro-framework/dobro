defmodule Dobro.Schema.DefaultsTest do
  use ExUnit.Case, async: true

  defmodule WithUseDefaults do
    use Dobro.Schema, defaults: [required: true]

    schema do
      field :id, :id
      field :label, :string, required: false
    end
  end

  defmodule WithSchemaDefaults do
    use Dobro.Schema

    schema defaults: [required: true] do
      field :id, :id
    end
  end

  test "use defaults: [required: true] apply to fields without an explicit required opt" do
    assert {:id, {:id, opts}} = List.keyfind(WithUseDefaults.__schema__(), :id, 0)
    assert Keyword.get(opts, :required) == true
  end

  test "explicit field opts override use defaults" do
    assert {:label, {:string, opts}} = List.keyfind(WithUseDefaults.__schema__(), :label, 0)
    assert Keyword.get(opts, :required) == false
  end

  test "schema defaults: [required: true] apply when passed to schema/2" do
    assert {:id, {:id, opts}} = List.keyfind(WithSchemaDefaults.__schema__(), :id, 0)
    assert Keyword.get(opts, :required) == true
  end

  defmodule Lists do
    use Dobro.Schema

    schema do
      field :plain, list_of(:string)
      field :unset, list_of(:string), default: nil
      field :empty, list_of(:string), default: []
      field :required, list_of(:string), default: nil, required: true
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  defmodule UnsetByDefault do
    use Dobro.Schema

    schema defaults: [default: nil] do
      field :tags, list_of(:string)
      field :name, :string
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  describe "a list's default:" do
    test "without one, a list left out or nil is empty" do
      assert {:ok, %{plain: []}} = Lists.new(%{required: ["x"]})
      assert {:ok, %{plain: []}} = Lists.new(%{plain: nil, required: ["x"]})
    end

    test "default: nil keeps a list left out or nil apart from an empty one" do
      assert {:ok, %{unset: nil}} = Lists.new(%{required: ["x"]})
      assert {:ok, %{unset: nil}} = Lists.new(%{unset: nil, required: ["x"]})
      assert {:ok, %{unset: []}} = Lists.new(%{unset: [], required: ["x"]})
      assert {:ok, %{unset: ["a"]}} = Lists.new(%{unset: ["a"], required: ["x"]})
    end

    test "default: [] is what a list left out gets" do
      assert {:ok, %{empty: []}} = Lists.new(%{required: ["x"]})
    end

    test "a required list is still required" do
      assert {:error, [%{reason: :required, path: :required}]} = Lists.new(%{})
    end

    test "a schema's defaults: [default: nil] leaves its lists unset" do
      assert {:ok, %{tags: nil, name: nil}} = UnsetByDefault.new(%{})
      assert {:ok, %{tags: []}} = UnsetByDefault.new(%{tags: []})
    end
  end
end
