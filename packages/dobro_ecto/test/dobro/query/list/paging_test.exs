defmodule Dobro.Query.List.PagingTest do
  use ExUnit.Case, async: true

  alias Dobro.Infra.Data.Query.Spec
  alias Dobro.Query.List

  @spec_ %Spec{module: nil, type: :list, schema: nil, default_limit: 20, max_limit: 500}

  test "uses the default page size and the first page" do
    assert {1, 20} = List.page_params(%{}, @spec_)
  end

  test "caps the page size at max_limit" do
    assert {1, 500} = List.page_params(%{page_size: 10_000_000}, @spec_)
    assert {1, 500} = List.page_params(%{"limit" => 10_000_000}, @spec_)
  end

  test "zero, negative and non-integer values fall back instead of erroring" do
    assert {1, 20} = List.page_params(%{page: 0, page_size: 0}, @spec_)
    assert {1, 20} = List.page_params(%{page: -3, page_size: -1}, @spec_)
    assert {1, 20} = List.page_params(%{page: "2", page_size: "x"}, @spec_)
  end

  test "keeps valid client values" do
    assert {3, 50} = List.page_params(%{page: 3, page_size: 50}, @spec_)
  end

  defmodule CountingRepo do
    def all(_query, _opts), do: [%{id: 1}]

    def aggregate(_query, :count, _opts) do
      send(self(), :counted)
      1
    end
  end

  describe "the total" do
    import Ecto.Query

    @counted %Spec{
      module: nil,
      type: :list,
      schema: nil,
      root_binding: :item,
      fields: %{id: {:column, :item, :id}},
      default_limit: 20,
      max_limit: 500,
      count: :exact
    }

    test "is counted when the query counts" do
      query = from(i in "items", as: :item)

      assert {:ok, %{meta: %{total_count: 1}}} =
               List.run(query, %{}, @counted, repo: CountingRepo)

      assert_received :counted
    end

    defmodule EstimatingRepo do
      def all(_query, _opts), do: [%{id: 1}]

      def explain(query, opts) do
        send(self(), {:explained, query, opts})
        [%{"Plan" => %{"Plan Rows" => 1234}}]
      end

      def aggregate(_query, :count, _opts) do
        send(self(), :counted)
        1
      end
    end

    test "is the planner's estimate, read through the repo, when the query estimates" do
      query = from(i in "items", as: :item, order_by: i.id)
      opts = [repo: EstimatingRepo, strategy_opts: [owner: [:tenant]]]

      assert {:ok, %{meta: %{total_count: 1234, total_pages: 62}}} =
               List.run(query, %{}, %{@counted | count: :estimated}, opts)

      # The repo's own options (its tenant filter), and no order to plan.
      assert_received {:explained, %Ecto.Query{order_bys: []}, [owner: [:tenant]]}
      refute_received :counted
    end

    test "is not counted when the caller reads none" do
      query = from(i in "items", as: :item)

      assert {:ok, %{items: [%{id: 1}]}} =
               List.run(query, %{}, @counted, repo: CountingRepo, count: :skip)

      refute_received :counted
    end
  end
end
