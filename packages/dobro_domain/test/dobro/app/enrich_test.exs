defmodule Dobro.App.EnrichTest do
  use ExUnit.Case, async: true

  alias Dobro.App.{Enrich, ExecutionContext, Selection}

  defmodule Loader do
    def load(ids, _context), do: Map.new(ids, &{&1, %{id: &1, name: "Name #{&1}"}})

    def load_with(ids, _context, prefix),
      do: Map.new(ids, &{&1, %{id: &1, name: prefix <> "#{&1}"}})
  end

  describe "spec!/3" do
    test "reads a key on the row, a field, or a path" do
      assert %{path: [], key: :a_id, into: :a, with: {Loader, :load}} =
               Enrich.spec!([[key: :a_id, into: :a, with: {Loader, :load}]], __ENV__)

      assert %{path: [:b]} =
               Enrich.spec!([:b, [key: :a_id, into: :a, with: {Loader, :load}]], __ENV__)

      assert %{path: [[:b, :c], :d], with: {:api, SomePort, :list_options}} =
               Enrich.spec!(
                 [[[:b, :c], :d], [key: :a_id, into: :a, api: {SomePort, :list_options}]],
                 __ENV__
               )
    end

    test "compiles another package's loader, and refuses what it is told to" do
      loaders = [from: fn {repo, query}, _env -> {:mfa, Loader, :load_with, [repo, query]} end]

      assert %{with: {:mfa, Loader, :load_with, [R, Q]}} =
               Enrich.spec!([[key: :a_id, into: :a, from: {R, Q}]], __ENV__, loaders: loaders)

      assert_raise ArgumentError, ~r/enrich from: not here/, fn ->
        Enrich.spec!([[key: :a_id, into: :a, from: {R, Q}]], __ENV__, refuse: [from: "not here"])
      end

      assert_raise ArgumentError, ~r/requires one of api:, with:/, fn ->
        Enrich.spec!([[key: :a_id, into: :a, from: {R, Q}]], __ENV__)
      end
    end

    test "needs key:, into: and one loader" do
      assert_raise ArgumentError, ~r/requires key:/, fn ->
        Enrich.spec!([[into: :a, with: {Loader, :load}]], __ENV__)
      end

      assert_raise ArgumentError, ~r/only one of/, fn ->
        Enrich.spec!([[key: :a_id, into: :a, with: {Loader, :load}, api: {P, :r}]], __ENV__)
      end
    end
  end

  describe "run/3" do
    test "names a node with an mfa loader's extra arguments" do
      enrich = %{path: [], key: :a_id, into: :a, with: {:mfa, Loader, :load_with, ["A"]}}
      assert Enrich.run(%{a_id: 1}, [enrich], %{}) == %{a_id: 1, a: %{id: 1, name: "A1"}}
    end

    test "reads the selection from an execution context" do
      enrich = %{path: [:b], key: :a_id, into: :a, with: {Loader, :load}}
      unselected = %ExecutionContext{selection: Selection.new(b: [:a_id])}
      selected = %ExecutionContext{selection: Selection.new(b: [:a_id, a: [:name]])}

      assert Enrich.run(%{b: %{a_id: 1}}, [enrich], unselected) == %{b: %{a_id: 1}}
      assert %{b: %{a: %{name: "Name 1"}}} = Enrich.run(%{b: %{a_id: 1}}, [enrich], selected)
    end

    test "keeps a struct node a struct, with the option beside its id" do
      enrich = %{path: [:b], key: :a_id, into: :a, with: {Loader, :load}}
      node = %URI{port: nil} |> Map.put(:a_id, 2)
      assert %{b: %URI{} = enriched} = Enrich.run(%{b: node}, [enrich], %{})
      assert %{a: %{id: 2, name: "Name 2"}} = Map.from_struct(enriched)
    end
  end
end
