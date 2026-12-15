defmodule Dobro.Infra.Data.Query.Enrich do
  @moduledoc """
  A read repo's own enrich loader, `from: {ReadRepo, QueryModule}`: another
  query of a read repo, called as a loader. Everything else about enrich
  (paths, selection, `api:` and `with:`) is `Dobro.App.Enrich`, which a
  `defquery`'s runner calls.
  """

  alias Dobro.App.ExecutionContext
  alias Dobro.Infra.Data.ReadRepo.Context, as: RepoContext

  @doc false
  # Compiles `from: {ReadRepo, QueryModule}` into a `Dobro.App.Enrich` loader.
  def compile_from!({repo, query_module}, env) do
    {:mfa, __MODULE__, :load_query, [Macro.expand(repo, env), Macro.expand(query_module, env)]}
  end

  def compile_from!(other, _env) do
    raise ArgumentError, "enrich from: expects {ReadRepo, QueryModule}, got: #{inspect(other)}"
  end

  @doc """
  Runs `repo.run(query_module, %{ids: ids, query: ...}, context, count: :skip)`
  and indexes its `%{items: items}` (or `:entries`) by `:id`. It is called as
  a loader: no count, and without the read's selection, so every field the
  query declares is loaded.
  """
  def load_query(ids, context, repo, query_module) do
    args = %{ids: ids, query: %{page: 1, page_size: max(length(ids), 1)}}

    case repo.run(query_module, args, without_selection(context), count: :skip) do
      {:ok, %{items: items}} when is_list(items) -> Dobro.App.Enrich.index_by_id(items)
      {:ok, %{entries: entries}} when is_list(entries) -> Dobro.App.Enrich.index_by_id(entries)
      _ -> %{}
    end
  end

  defp without_selection(%RepoContext{} = context), do: %{context | selection: nil}
  defp without_selection(%ExecutionContext{} = context), do: %{context | selection: nil}
  defp without_selection(context), do: context
end
