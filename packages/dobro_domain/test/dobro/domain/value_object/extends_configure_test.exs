defmodule Dobro.Domain.ValueObject.ExtendsConfigureTest do
  use ExUnit.Case, async: true

  # An address any form may leave partly or wholly blank.
  defmodule Address do
    use Dobro.Domain.ValueObject, blank_as_nil: true

    schema do
      field :line1, :string, trim: true
      field :town, :string, trim: true
      field :postcode, :string, trim: true
    end
  end

  # One that must be postable: the same fields, tightened, and never blank.
  defmodule PostableAddress do
    use Dobro.Domain.ValueObject

    schema extends: Dobro.Domain.ValueObject.ExtendsConfigureTest.Address do
      configure [:line1, :town, :postcode], required: true
      configure :postcode, validate: [{:format, "^[A-Z0-9 ]+$"}]
    end
  end

  test "the loose parent takes a partial address, and a blank one as none" do
    assert {:ok, %Address{town: "Leeds", line1: nil}} = Address.new(%{town: " Leeds "})
    assert {:ok, nil} = Address.new(%{town: " ", line1: ""})
  end

  test "the configured child requires its fields, blank or not" do
    assert {:error, _} = PostableAddress.new(%{town: "Leeds"})
    assert {:error, _} = PostableAddress.new(%{town: " ", line1: ""})
  end

  test "the configured child keeps the parent's other options and adds its validation" do
    assert {:error, _} = PostableAddress.new(%{line1: "1 Road", town: "Leeds", postcode: "ls1"})

    assert {:ok, %PostableAddress{line1: "1 Road", town: "Leeds", postcode: "LS1 1AA"}} =
             PostableAddress.new(%{line1: " 1 Road ", town: "Leeds", postcode: " LS1 1AA "})
  end
end
