defmodule Dobro.App.Command.IdentityShorthandTest do
  use ExUnit.Case, async: true

  defmodule Ref do
    use Dobro.Contract

    defcontract Ref do
      field :type, :string
      field :id, :string
    end
  end

  defmodule BySubject do
    use Dobro.App.Command

    identity :subject, Ref.Ref
    create_identity :id, :uuid, generate: {Dobro.Domain.Id, :generate}
    load :optional
  end

  defmodule ById do
    use Dobro.App.Command

    identity do
      field :id, :id
    end
  end

  test "identity name, type declares an identity of that one field" do
    assert Keyword.keys(BySubject.__identity__().__schema__()) == [:subject]

    {:ok, command} = BySubject.new(%{subject: %{type: "case", id: "c-1"}})
    assert %Ref.Ref{type: "case", id: "c-1"} = command.identity.subject
  end

  test "its fields are required, as in an identity block" do
    assert {:error, _} = BySubject.new(%{})
  end

  test "create_identity name, type, opts takes the field's options" do
    {:ok, command} = BySubject.new(%{subject: %{type: "case", id: "c-1"}})
    assert is_binary(command.create_identity.id)
  end

  test "the block form is unchanged" do
    assert Keyword.keys(ById.__identity__().__schema__()) == [:id]
  end
end
