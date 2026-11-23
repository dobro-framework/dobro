defmodule Dobro.App.Api.RouteSurfacesTest do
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
      port: Dobro.App.Api.RouteSurfacesTest.ItemsPort,
      context: {Dobro.App.Api.RouteSurfacesTest, :items},
      surfaces: [:graphql]

    route :ping, query: Queries.Ping, to: Queries.Handler, policy: :public
    route :ping_ai, query: Queries.Ping, to: Queries.Handler, policy: :public, surfaces: [:ai]

    route :ping_inside,
      query: Queries.Ping,
      to: Queries.Handler,
      policy: :public,
      surfaces: []
  end

  defp surfaces(name), do: ItemsApi.__queries__(name) |> elem(1) |> Keyword.fetch!(:surfaces)

  test "a route without surfaces is on its API's" do
    assert surfaces(:ping) == [:graphql]
  end

  test "a route's own surfaces replace its API's" do
    assert surfaces(:ping_ai) == [:ai]
  end

  test "a route on no surface still runs in-process" do
    assert surfaces(:ping_inside) == []

    context =
      ExecutionContext.new(
        auth_context: AuthContext.new(actor: SystemActor.new()),
        tenant: TenantContext.new(id: 1)
      )

    assert {:ok, true} = ItemsApi.ping_inside(%{}, context)
  end
end
