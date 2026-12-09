defmodule Dobro.Domain.IdentityTest do
  use ExUnit.Case, async: true

  alias Dobro.Domain.Identity

  defmodule Ref do
    use Dobro.Domain.ValueObject

    schema do
      field :type, :string
      field :id, :string
    end
  end

  defmodule RefContract do
    use Dobro.Contract

    defcontract Ref do
      field :type, :string
      field :id, :string
    end
  end

  test "a scalar identity is its own string" do
    assert Identity.key("01931b") == "01931b"
    assert Identity.key(7) == "7"
  end

  test "a map identity is its fields, sorted by name" do
    assert Identity.key(%{subject_type: "case", subject_id: "c-1", identifier: "call"}) ==
             "identifier:call:subject_id:c-1:subject_type:case"
  end

  test "a field holding a value is spread into prefixed fields, as if they were flat" do
    flat = Identity.key(%{subject_type: "case", subject_id: "c-1", identifier: "call"})

    assert Identity.key(%{subject: %{type: "case", id: "c-1"}, identifier: "call"}) == flat

    assert Identity.key(%{subject: Ref.load!(%{type: "case", id: "c-1"}), identifier: "call"}) ==
             flat

    {:ok, contract} = RefContract.Ref.new(%{type: "case", id: "c-1"})
    assert Identity.key(%{subject: contract, identifier: "call"}) == flat
  end

  test "a struct that is no schema is a scalar" do
    assert Identity.key(%{on: ~D[2026-01-02]}) == "on:2026-01-02"
  end
end
