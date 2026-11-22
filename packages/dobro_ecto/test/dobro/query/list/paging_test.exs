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
end
