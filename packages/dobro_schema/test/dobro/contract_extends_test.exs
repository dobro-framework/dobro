defmodule Dobro.ContractExtendsTest do
  use ExUnit.Case, async: true

  defmodule Sample do
    use Dobro.Contract

    defschema Fields do
      field :name, :string, required: true
      field :count, :integer, default: 0
    end

    defcontract Create, extends: Fields

    defcontract Update, extends: Fields do
      field :note, :string
      # Override parent required/default.
      field :count, :integer, required: true
    end
  end

  test "child inherits parent fields" do
    assert {:ok, %Sample.Create{name: "a"}} = Sample.Create.new(%{name: "a", count: 1})
    assert :name in Sample.Create.__fields__()
    assert :count in Sample.Create.__fields__()
  end

  test "child can add and override fields" do
    assert {:ok, %Sample.Update{name: "a", count: 2, note: "n"}} =
             Sample.Update.new(%{name: "a", count: 2, note: "n"})

    # Parent defaulted `count`; child marks it required.
    assert {:error, _} = Sample.Update.new(%{name: "a", note: "n"})
    assert :note in Sample.Update.__fields__()
  end

  test "a new contract starts from its fields' defaults" do
    assert %Sample.Create{count: 0} = %Sample.Create{}
    assert {:ok, %Sample.Create{name: "a", count: 0}} = Sample.Create.new(%{name: "a"})
    assert {:ok, %Sample.Create{count: 3}} = Sample.Create.new(%{name: "a", count: 3})
  end

  test "load/1 hydrates without requiring validated input" do
    # Defaults are not applied on load — only present keys are hydrated.
    assert {:ok, %Sample.Create{name: "a", count: nil}} =
             Sample.Create.load(%{"name" => "a"})

    assert {:ok, nil} = Sample.Create.load(nil)
  end

  defmodule Addresses do
    use Dobro.Contract

    defcontract Address do
      field :line1, :string, trim: true
      field :town, :string, trim: true
      field :postcode, :string, trim: true
    end

    defcontract Postable, extends: Address do
      configure [:line1, :town, :postcode], required: true
      configure :postcode, validate: [{:format, "^[A-Z0-9 ]+$"}]
    end
  end

  # Extends a contract of another module, named through the caller's aliases.
  defmodule Offices do
    use Dobro.Contract

    alias Dobro.ContractExtendsTest.Addresses, as: Shared
    alias Dobro.ContractExtendsTest.Addresses.Postable

    defcontract OfficeAddress, extends: Shared.Address do
      configure :town, required: true
    end

    defcontract BranchAddress, extends: Postable
  end

  test "extends: names its parent through the caller's aliases" do
    assert Offices.OfficeAddress.__fields__() == Addresses.Address.__fields__()
    assert {:error, _} = Offices.OfficeAddress.new(%{line1: "1 Road"})

    assert {:ok, %Offices.OfficeAddress{town: "Leeds"}} =
             Offices.OfficeAddress.new(%{town: "Leeds"})

    {:string, opts} = Offices.BranchAddress.__schema__(:postcode)
    assert opts[:required] == true
  end

  test "a configured contract casts with its inherited fields' new options" do
    assert {:ok, %Addresses.Address{town: "Leeds"}} = Addresses.Address.new(%{town: " Leeds "})

    assert {:error, _} = Addresses.Postable.new(%{town: "Leeds"})

    assert {:error, _} =
             Addresses.Postable.new(%{line1: "1 Road", town: "Leeds", postcode: "ls1"})

    assert {:ok, %Addresses.Postable{line1: "1 Road", postcode: "LS1 1AA"}} =
             Addresses.Postable.new(%{line1: " 1 Road ", town: "Leeds", postcode: "LS1 1AA"})
  end
end
