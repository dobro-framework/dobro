defmodule Dobro.App.QueryCoverage do
  @moduledoc """
  Checks that every field a query returns is one its read query declares.

  A query handler's `handle Query, :repo_fn` runs the read repo's `defquery`
  behind `repo_fn`, and the result is cast to `Query`'s result contract. A
  contract field the defquery does not declare (as a field, computed field,
  preload, enrichment or mapping) comes back nil, for some callers or all. Run
  this from a test:

      test "every query result field is declared by its read query" do
        assert Dobro.App.QueryCoverage.checked(:my_app) != []
        assert Dobro.App.QueryCoverage.gaps(:my_app) == []
      end

  Handlers whose repo function is not a defquery (hand-written reads, block
  handlers) are not checked.
  """

  alias Dobro.Schema.ListOf

  @type gap :: %{
          query: module(),
          repo: module(),
          function: atom(),
          missing: [atom()]
        }

  @doc "Every query in `app` whose result has fields its read query does not declare."
  @spec gaps(atom()) :: [gap()]
  def gaps(app) do
    for {query, repo, function, spec} <- checked_entries(app),
        missing = contract_fields(query, spec.type) -- declared(spec, repo),
        missing != [] do
      %{query: query, repo: repo, function: function, missing: missing}
    end
  end

  @doc """
  The queries `gaps/1` checks. Assert it is not empty, so a misconfigured app
  (no adapter registry, say) cannot pass by checking nothing.
  """
  @spec checked(atom()) :: [module()]
  def checked(app), do: for({query, _, _, _} <- checked_entries(app), do: query)

  defp checked_entries(app) do
    for handler <- handlers(app),
        {query, function} <- handler.__handles__(),
        repo = adapter(handler),
        spec_module = repo && query_module(repo, function),
        spec = spec_module && spec_module.__spec__(),
        spec.type in [:one, :list],
        do: {query, repo, function, spec}
  end

  @doc "A readable report of `gaps/1`, one line per query."
  @spec format([gap()]) :: String.t()
  def format(gaps) do
    Enum.map_join(gaps, "\n", fn gap ->
      "#{inspect(gap.query)} (#{inspect(gap.repo)}.#{gap.function}) returns fields its query " <>
        "does not declare: #{inspect(gap.missing)}"
    end)
  end

  defp handlers(app) do
    Application.load(app)
    {:ok, modules} = :application.get_key(app, :modules)

    Enum.filter(modules, fn module ->
      Code.ensure_loaded?(module) and function_exported?(module, :__handles__, 0)
    end)
  end

  # The configured adapter, not the one active now: tests swap ports for mocks.
  defp adapter(handler) do
    with true <- function_exported?(handler, :__repo_port__, 0),
         port when not is_nil(port) <- handler.__repo_port__(),
         repo when not is_nil(repo) <- registered_adapter(port),
         true <- Code.ensure_loaded?(repo) and function_exported?(repo, :__queries__, 0) do
      repo
    else
      _ -> nil
    end
  end

  defp registered_adapter(port) do
    Dobro.Config.adapter_registry!().registry()
    |> Enum.find_value(fn
      {^port, _opts, adapter} -> adapter
      _ -> nil
    end)
  end

  defp query_module(repo, function), do: Map.get(repo.__queries__(), function)

  defp declared(spec, repo) do
    mappings =
      if function_exported?(repo, :__mappings__, 0) do
        %{fields: fields, associations: associations} = repo.__mappings__()
        Map.keys(fields) ++ Map.keys(associations)
      else
        []
      end

    Map.keys(spec.fields) ++
      Map.keys(spec.computed) ++
      Enum.map(spec.preloads, & &1.name) ++
      Enum.map(spec.enriches, & &1.into) ++
      mappings
  end

  defp contract_fields(query, type) do
    with true <- Code.ensure_loaded?(query) and function_exported?(query, :__result__, 0),
         result when is_atom(result) <- query.__result__(),
         true <- Code.ensure_loaded?(result) and function_exported?(result, :__schema__, 0) do
      schema = result.__schema__()

      case {type, Keyword.get(schema, :items)} do
        {:list, {%ListOf{of_type: item}, _}} when is_atom(item) -> Keyword.keys(item.__schema__())
        _ -> Keyword.keys(schema)
      end
    else
      _ -> []
    end
  end
end
