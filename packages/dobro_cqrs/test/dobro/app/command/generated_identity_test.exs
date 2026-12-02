defmodule Dobro.App.Command.GeneratedIdentityTest do
  # A create command generates its aggregate's id when the command is built
  # (dispatch), so it arrives identified and runs in that aggregate's actor.
  use ExUnit.Case, async: true

  @uuid "0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b"
  @v7 ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

  defmodule CreateThing do
    use Dobro.App.Command

    identity do
      field :id, :uuid, generate: {Dobro.Domain.Id, :generate}
    end

    load :optional

    payload do
      field :name, :string
    end
  end

  defmodule RenameThing do
    use Dobro.App.Command

    identity do
      field :id, :uuid
    end

    payload do
      field :name, :string
    end
  end

  test "a create command without an id is given a new v7 id" do
    assert {:ok, %CreateThing{identity: %{id: id}, payload: %{name: "Ada"}}} =
             CreateThing.new(%{name: "Ada"})

    assert id =~ @v7
  end

  test "each create command gets its own id" do
    {:ok, %{identity: %{id: first}}} = CreateThing.new(%{name: "Ada"})
    {:ok, %{identity: %{id: second}}} = CreateThing.new(%{name: "Ada"})

    refute first == second
  end

  test "an id the caller supplies is kept" do
    assert {:ok, %CreateThing{identity: %{id: @uuid}}} =
             CreateThing.new(%{id: @uuid, name: "Ada"})
  end

  test "a supplied id that is not a UUID is refused" do
    assert {:error, errors} = CreateThing.new(%{id: "12", name: "Ada"})
    assert Enum.any?(errors, &(&1.reason == :invalid))
  end

  test "the command declares load :optional, so its actor creates when missing" do
    assert CreateThing.__load_mode__() == :optional
  end

  test "an update command never invents an id" do
    assert {:error, errors} = RenameThing.new(%{name: "Ada"})
    assert Enum.any?(errors, &(&1.reason == :required))
  end
end
