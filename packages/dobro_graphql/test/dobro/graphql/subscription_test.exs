defmodule Dobro.Graphql.SubscriptionTest do
  use ExUnit.Case, async: true

  defmodule Item do
    use Dobro.Schema

    schema do
      field :id, :id
      field :status, :string
    end
  end

  defmodule ProgressArgs do
    use Dobro.Schema

    schema do
      field :id, :id, required: true
    end
  end

  defmodule GetItem do
    def __result__, do: Dobro.Graphql.SubscriptionTest.Item
    def __schema__, do: []
  end

  defmodule Topics do
    def progress_topic(%{id: id}), do: "item:#{id}"
  end

  defmodule ItemsPort do
    use Dobro.Spec.Port

    @callback ping() :: :ok
  end

  defmodule ProgressApi do
    use Dobro.App.Api,
      port: Dobro.Graphql.SubscriptionTest.ItemsPort,
      context: {Dobro.Graphql.SubscriptionTest, :items},
      surfaces: [:graphql]

    def ping, do: :ok

    subscription :progress,
      args: Dobro.Graphql.SubscriptionTest.ProgressArgs,
      result: Dobro.Graphql.SubscriptionTest.GetItem,
      topic: {Dobro.Graphql.SubscriptionTest.Topics, :progress_topic},
      policy: :authenticated

    subscription :updated,
      args: Dobro.Graphql.SubscriptionTest.ProgressArgs,
      result: Dobro.Graphql.SubscriptionTest.Item,
      topic: {Dobro.Graphql.SubscriptionTest.Topics, :progress_topic},
      policy: :authenticated
  end

  defmodule Notation do
    use Dobro.Graphql.Schema,
      apis: [Dobro.Graphql.SubscriptionTest.ProgressApi],
      surfaces: [:graphql]
  end

  defmodule Schema do
    use Absinthe.Schema
    use Dobro.Graphql.Schema.Root, modules: [Notation]

    query do
      field :health, :string do
        resolve(fn _, _ -> {:ok, "ok"} end)
      end
    end

    object :items_get_item_result do
      field :id, :id
      field :status, :string
    end
  end

  alias Dobro.App.Auth.{AuthContext, TenantContext}
  alias Dobro.App.ExecutionContext

  defp context(actor, tenant) do
    %{context: ExecutionContext.new(auth_context: AuthContext.new(actor: actor), tenant: tenant)}
  end

  defp config(name),
    do: Absinthe.Type.function(Schema.__absinthe_type__(:subscription).fields[name], :config)

  test "a query result is reused and the topic carries the subscriber's tenant" do
    field = Schema.__absinthe_type__(:subscription).fields.progress
    assert field.type == :items_get_item_result

    tenant = TenantContext.new(%{id: 3, identifier: "acme"})

    assert {:ok, topic: "id:3:item:7"} =
             config(:progress).(%{id: "7"}, context(%{id: 1, type: "user"}, tenant))
  end

  test "an anonymous subscriber is refused" do
    tenant = TenantContext.new(%{id: 3, identifier: "acme"})

    assert {:error, %{message: _}} = config(:progress).(%{id: "7"}, context(nil, tenant))
  end

  test "publishers send to the owning tenant's topic and the global one" do
    assert ["id:3:item:7", "global:item:7"] =
             Dobro.App.Api.publish_topics(ProgressApi, :progress, %{id: "7"}, 3)

    assert ["global:item:7"] =
             Dobro.App.Api.publish_topics(ProgressApi, :progress, %{id: "7"}, nil)
  end

  test "a subscription must declare a policy" do
    assert_raise ArgumentError, ~r/must declare `policy:` or `policies:`/, fn ->
      Code.compile_quoted(
        quote do
          defmodule NoPolicyApi do
            use Dobro.App.Api,
              port: Dobro.Graphql.SubscriptionTest.ItemsPort,
              context: {Dobro.Graphql.SubscriptionTest, :items}

            subscription :progress,
              args: Dobro.Graphql.SubscriptionTest.ProgressArgs,
              result: Dobro.Graphql.SubscriptionTest.Item,
              topic: {Dobro.Graphql.SubscriptionTest.Topics, :progress_topic}
          end
        end
      )
    end
  end

  test "a contract result is emitted as an object" do
    field = Schema.__absinthe_type__(:subscription).fields.updated

    assert field.type == :items_item
    assert %Absinthe.Type.Object{identifier: :items_item} = Schema.__absinthe_type__(:items_item)
  end
end
