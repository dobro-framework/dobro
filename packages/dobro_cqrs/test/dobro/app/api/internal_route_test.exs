defmodule Dobro.App.Api.InternalRouteTest do
  use ExUnit.Case, async: true

  alias Dobro.App.Auth.{AuthContext, SystemActor, TenantContext}
  alias Dobro.App.ExecutionContext

  defmodule Queries do
    use Dobro.App.QueryDefinition

    query Ping do
      payload do: nil
      result :boolean
    end

    query_handler Handler do
      handle Ping, query, _context do
        pipeline(query) |> put_result(true) |> finalize(:result)
      end
    end
  end

  defmodule ItemsPort do
    use Dobro.Spec.Port
  end

  defmodule ItemsApi do
    use Dobro.App.Api,
      port: Dobro.App.Api.InternalRouteTest.ItemsPort,
      context: {Dobro.App.Api.InternalRouteTest, :items},
      surfaces: [:graphql]

    route :ping, query: Queries.Ping, to: Queries.Handler, policy: :public, surfaces: [:ai]
    route :ping_inside, query: Queries.Ping, to: Queries.Handler, policy: :public, internal: true
  end

  defp surfaces(name), do: ItemsApi.__queries__(name) |> elem(1) |> Keyword.fetch!(:surfaces)

  test "a route is on its API's surfaces plus its own" do
    assert Enum.sort(surfaces(:ping)) == [:ai, :graphql]
  end

  test "an internal route is on no surface, and still runs in-process" do
    assert surfaces(:ping_inside) == []

    context =
      ExecutionContext.new(
        auth_context: AuthContext.new(actor: SystemActor.new()),
        tenant: TenantContext.new(id: 1)
      )

    assert {:ok, true} = ItemsApi.ping_inside(%{}, context)
  end

  test "an internal route cannot also list surfaces" do
    assert_raise ArgumentError, ~r/`internal: true` cannot also list `surfaces:`/, fn ->
      Code.compile_string("""
      defmodule Dobro.App.Api.InternalRouteTest.BadApi do
        use Dobro.App.Api,
          port: Dobro.App.Api.InternalRouteTest.ItemsPort,
          context: {Dobro.App.Api.InternalRouteTest, :bad}

        route :ping,
          query: Dobro.App.Api.InternalRouteTest.Queries.Ping,
          to: Dobro.App.Api.InternalRouteTest.Queries.Handler,
          policy: :public,
          internal: true,
          surfaces: [:ai]
      end
      """)
    end
  end
end
