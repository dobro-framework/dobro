defmodule Dobro.Domain.ValueObject.InvariantsTest do
  use ExUnit.Case, async: true

  # A rule between two fields, written as a plain pattern: it must see a field
  # the input leaves out as its default (or nil), not as missing.
  defmodule Delivery do
    use Dobro.Domain.ValueObject

    schema do
      field :method, :string, default: "post"
      field :address, :string
      field :fees, list_of(:integer), default: []
    end

    definvariant post_needs_an_address(%{method: "post", address: nil}),
      do: {:error, :address_required}

    definvariant post_needs_an_address(_), do: :ok

    definvariant fees_need_an_address(%{address: nil, fees: [_ | _]}),
      do: {:error, :address_required_for_fees}

    definvariant fees_need_an_address(_), do: :ok
  end

  defp reasons({:error, errors}), do: errors |> List.wrap() |> Enum.map(& &1.reason)

  test "an invariant sees a field the input leaves out as nil" do
    assert [:address_required_for_fees] =
             reasons(Delivery.new(%{method: "collect", fees: [5]}))
  end

  test "an invariant sees a defaulted field the input leaves out as its default" do
    assert [:address_required] = reasons(Delivery.new(%{}))
    assert {:ok, %Delivery{method: "post"}} = Delivery.new(%{address: "1 High St"})
  end

  test "load keeps what was stored, without checking invariants" do
    assert {:ok, %Delivery{address: nil}} = Delivery.load(%{method: "post"})
  end
end
