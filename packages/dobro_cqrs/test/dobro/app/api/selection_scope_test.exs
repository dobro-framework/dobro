defmodule Dobro.App.Api.SelectionScopeTest do
  # A request's field selection is for the route it called. Its handler's
  # context carries none, so the routes it calls in turn read whole results.
  use ExUnit.Case, async: true

  alias Dobro.App.Auth.{AuthContext, SystemActor, TenantContext}
  alias Dobro.App.{ExecutionContext, Selection}

  defmodule Repo do
    def __allowed_scopes__, do: [:tenant]
    def strategy, do: :tenant_id

    # Reports the selection the read was narrowed to (`:none`: every field).
    def get_item(_args), do: {:ok, %{read: :none}}
    def get_item(_args, context), do: {:ok, %{read: context.selection || :none}}
  end

  defmodule Queries do
    use Dobro.App.QueryDefinition

    defquery GetItem do
      payload do
        field :id, :id
      end
    end

    defquery GetOuter do
      payload do
        field :id, :id
      end
    end

    defquery_handler Handler do
      handle GetItem, query, context do
        pipeline(query, context)
        |> call(:get_item, repo: Dobro.App.Api.SelectionScopeTest.Repo)
        |> finalize(:result)
      end

      # Reads its own item, then another route's, passing its context on.
      handle GetOuter, query, context do
        {:ok, %{read: inner}} =
          Dobro.App.Api.SelectionScopeTest.ItemsApi.get_item(%{id: 2}, context)

        {:ok, %{read: narrowed}} =
          Dobro.App.Api.SelectionScopeTest.ItemsApi.get_item(
            %{id: 3},
            ExecutionContext.selecting(context, [:name])
          )

        pipeline(query, context)
        |> call(:get_item, repo: Dobro.App.Api.SelectionScopeTest.Repo)
        |> bind(fn pipeline ->
          put_result(pipeline, %{
            own: pipeline.state.result.read,
            inner: inner,
            narrowed: narrowed,
            handler_context: context.selection
          })
        end)
        |> finalize(:result)
      end
    end
  end

  defmodule ItemsPort do
    use Dobro.Spec.Port
  end

  defmodule ItemsApi do
    use Dobro.App.Api,
      port: Dobro.App.Api.SelectionScopeTest.ItemsPort,
      context: {Dobro.App.Api.SelectionScopeTest, :items},
      surfaces: []

    route :get_item, query: Queries.GetItem, to: Queries.Handler, policy: :public
    route :get_outer, query: Queries.GetOuter, to: Queries.Handler, policy: :public
  end

  defp request(fields) do
    ExecutionContext.new(
      auth_context: AuthContext.new(actor: SystemActor.new()),
      tenant: TenantContext.new(id: 1),
      selection: Selection.new(fields)
    )
  end

  test "the route a request called reads what it selected" do
    assert {:ok, %{read: %Selection{fields: fields}}} =
             ItemsApi.get_item(%{id: 1}, request([:id]))

    assert MapSet.equal?(fields, MapSet.new([:id]))
  end

  test "routes its handler calls with its context read whole, unless it narrows them" do
    assert {:ok, result} = ItemsApi.get_outer(%{id: 1}, request([:id]))

    assert MapSet.equal?(result.own.fields, MapSet.new([:id]))
    assert result.handler_context == nil
    assert result.inner == :none
    assert MapSet.equal?(result.narrowed.fields, MapSet.new([:name]))
  end
end
