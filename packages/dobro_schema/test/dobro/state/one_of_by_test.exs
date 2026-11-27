defmodule Dobro.State.OneOfByTest do
  use ExUnit.Case, async: true
  import Dobro.Enum, only: [defenum: 2]

  defmodule CreateParams do
    use Dobro.Schema

    schema do
      field :resource, :string, required: true
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  defmodule NotifyParams do
    use Dobro.Schema

    schema do
      field :notification_identifier, :string, required: true
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  defenum ActionKind do
    value :create_resource
    value :send_notification
    value :archive
  end

  defmodule ActionParams do
    use Dobro.Schema.OneOfBy,
      types: [CreateParams, NotifyParams],
      by: :action,
      resolve: &__MODULE__.resolve/1

    def resolve(:create_resource), do: CreateParams
    def resolve(:send_notification), do: NotifyParams
    def resolve(:archive), do: :none
    def resolve(_), do: nil
  end

  defmodule Envelope do
    use Dobro.Schema

    schema do
      field :action, ActionKind, required: true
      field :params, ActionParams, required: true
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  test "casts params using sibling action field" do
    assert {:ok, %Envelope{action: :create_resource, params: %CreateParams{resource: "x"}}} =
             Envelope.new(%{action: :create_resource, params: %{resource: "x"}})
  end

  test "casts keyed exclusive envelope using sibling action" do
    assert {:ok, %Envelope{params: %NotifyParams{notification_identifier: "n1"}}} =
             Envelope.new(%{
               action: :send_notification,
               params: %{notify_params: %{notification_identifier: "n1"}}
             })
  end

  test "rejects when action does not resolve a member" do
    assert {:error, _errors} = Envelope.new(%{action: nil, params: %{resource: "x"}})
  end

  describe "a controller value with no member (:none)" do
    test "null satisfies a required field" do
      assert {:ok, %Envelope{action: :archive, params: nil}} =
               Envelope.new(%{action: :archive, params: nil})

      assert {:ok, %Envelope{params: nil}} = Envelope.new(%{action: :archive})
    end

    test "an empty map counts as null" do
      assert {:ok, %Envelope{params: nil}} = Envelope.new(%{action: :archive, params: %{}})
    end

    test "a value is refused" do
      assert {:error, errors} = Envelope.new(%{action: :archive, params: %{resource: "x"}})
      assert Enum.any?(List.wrap(errors), &match?(%{reason: :one_of_unexpected}, &1))
    end

    test "a keyed envelope is refused" do
      assert {:error, _errors} =
               Envelope.new(%{action: :archive, params: %{create_params: %{resource: "x"}}})
    end

    test "a kind with a member still requires a value" do
      assert {:error, errors} = Envelope.new(%{action: :create_resource, params: nil})
      assert Enum.any?(List.wrap(errors), &match?(%{reason: :required}, &1))
    end
  end

  defmodule KeyedOnly do
    use Dobro.Schema

    schema do
      field :params, ActionParams, required: true
    end

    def new(value), do: Dobro.Contract.Helpers.new(__MODULE__, value)
  end

  describe "a keyed envelope" do
    test "with a matching sibling is cast as that member" do
      assert {:ok, %Envelope{params: %CreateParams{resource: "x"}}} =
               Envelope.new(%{
                 action: :create_resource,
                 params: %{create_params: %{resource: "x"}}
               })
    end

    test "whose key disagrees with the sibling is refused" do
      assert {:error, errors} =
               Envelope.new(%{
                 action: :create_resource,
                 params: %{notify_params: %{notification_identifier: "n1"}}
               })

      assert Enum.any?(List.wrap(errors), &match?(%{reason: :one_of_mismatch}, &1))
    end

    test "without a sibling resolves the member from its key" do
      assert {:ok, %KeyedOnly{params: %NotifyParams{notification_identifier: "n1"}}} =
               KeyedOnly.new(%{params: %{notify_params: %{notification_identifier: "n1"}}})
    end

    test "without a sibling or a key cannot resolve" do
      assert {:error, _errors} = KeyedOnly.new(%{params: %{resource: "x"}})
    end
  end
end
