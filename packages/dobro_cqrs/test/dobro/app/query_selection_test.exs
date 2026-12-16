defmodule Dobro.App.QuerySelectionTest do
  use ExUnit.Case, async: true

  alias Dobro.App.ExecutionContext

  defmodule Repo do
    def __allowed_scopes__, do: [:tenant]
    def strategy, do: :tenant_id

    # Reports the selection the read was narrowed to (none when unnarrowed).
    def get_item(_args), do: {:ok, %{selection: :none}}
    def get_item(_args, context), do: {:ok, %{selection: context.selection}}
  end

  defmodule Queries do
    use Dobro.App.QueryDefinition

    defquery GetItem do
      payload do
        field :id, :id
      end
    end

    defquery GetWholeItem do
      payload do
        field :id, :id
      end
    end

    defquery_handler Handler do
      handle GetItem, query, context do
        pipeline(query, context)
        |> call(:get_item, repo: Dobro.App.QuerySelectionTest.Repo)
        |> finalize(:result)
      end

      handle GetWholeItem, query, context do
        pipeline(query, context)
        |> call(:get_item, repo: Dobro.App.QuerySelectionTest.Repo, selection: :all)
        |> finalize(:result)
      end
    end
  end

  defp context,
    do: %ExecutionContext{
      tenant: Dobro.App.Auth.TenantContext.new(id: 1),
      selection: %{fields: [:id]}
    }

  test "a read is narrowed to the request's selection" do
    {:ok, query} = Queries.GetItem.new(%{id: 1})
    assert {:ok, %{selection: %{fields: [:id]}}} = Queries.Handler.execute(query, context())
  end

  test "selection: :all reads the whole row" do
    {:ok, query} = Queries.GetWholeItem.new(%{id: 1})
    assert {:ok, %{selection: :none}} = Queries.Handler.execute(query, context())
  end
end
