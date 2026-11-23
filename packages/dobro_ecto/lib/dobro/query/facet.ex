defmodule Dobro.Query.Facet do
  @moduledoc """
  Runs distinct-value (facet) queries against Ecto queryables.

  Given a compiled `:facet` query spec and `args.field`, returns sorted unique
  non-nil string values for that column. Optional `args.query` filters use the
  same Flop-compatible ops as list queries.
  """

  import Ecto.Query

  alias Dobro.Error
  alias Dobro.Infra.Data.Query.Spec
  alias Dobro.Query.List.Filter
  alias Dobro.Query.Params

  @doc """
  Runs a facet query described by `spec` against `queryable` with `args`.

  Expects `args.field` (atom or string) naming a column in `spec.facets`.
  Optional `args.query` may include filters against `spec.filterable` fields.
  """
  @spec run(Ecto.Queryable.t(), map(), Spec.t(), keyword()) ::
          {:ok, [String.t()]} | {:error, term()}
  def run(queryable, args, %Spec{} = spec, opts \\ []) when is_map(args) do
    params = args |> Map.get(:query) |> Params.normalize_query()
    repo = Keyword.get(opts, :repo)
    strategy_opts = Keyword.get(opts, :strategy_opts, [])

    with {:ok, field} <- resolve_field(args, spec),
         :ok <- validate_filters(params, spec),
         {:ok, params} <- Filter.cast_filter_values(params, spec) do
      source = Map.fetch!(spec.fields, field)

      queryable
      |> base_query(spec)
      |> Filter.apply_filters(spec, params)
      |> apply_facet(source)
      |> fetch_values(repo, strategy_opts)
      |> then(fn
        {:ok, values} -> {:ok, Enum.map(values, &stringify/1)}
        error -> error
      end)
    end
  end

  defp resolve_field(args, %Spec{facets: facets}) do
    raw = Map.get(args, :field) || Map.get(args, "field")

    cond do
      is_nil(raw) or raw == "" ->
        {:error, Error.new(:query_validation_error, description: "field is required")}

      true ->
        field = Filter.normalize_field_name(raw)

        if MapSet.member?(facets, field) do
          {:ok, field}
        else
          {:error,
           Error.new(:query_validation_error,
             description: "invalid facet field: #{field}"
           )}
        end
    end
  end

  defp validate_filters(%{filters: filters}, spec) when is_list(filters) do
    errors =
      Enum.reduce(filters, [], fn filter, acc ->
        field = Filter.field_key(filter)

        acc =
          if MapSet.member?(spec.filterable, field),
            do: acc,
            else: ["invalid filter field: #{field}" | acc]

        case filter_op(filter) do
          {:error, :invalid_op} ->
            op = Map.get(filter, :op) || Map.get(filter, "op")
            ["invalid filter op: #{inspect(op)}" | acc]

          {:ok, _} ->
            acc
        end
      end)

    case errors do
      [] -> :ok
      errors -> {:error, Error.new(:query_validation_error, description: Enum.join(errors, ", "))}
    end
  end

  defp validate_filters(_, _), do: :ok

  defp base_query(queryable, %Spec{schema: schema, root_binding: binding}) do
    case queryable do
      %Ecto.Query{} -> queryable
      _ -> from(s in schema, as: ^binding)
    end
  end

  # Facet values feed a picker: a field with more distinct values than this
  # is not a facet, and an unbounded list would read the whole table.
  @max_facet_values 500

  defp apply_facet(queryable, source) do
    expr = field_expr(source)

    queryable
    |> where(^dynamic(not is_nil(^expr)))
    |> distinct(true)
    |> order_by(^[{:asc, expr}])
    |> limit(@max_facet_values)
    |> select(^expr)
  end

  defp field_expr({:column, binding, column}) do
    dynamic([{^binding, row}], field(row, ^column))
  end

  defp field_expr({:join, join, column}) do
    dynamic([{^join, row}], field(row, ^column))
  end

  defp field_expr({:expr, expr}), do: Spec.resolve_expr(expr)

  defp fetch_values(queryable, nil, _strategy_opts) do
    {:ok, Dobro.Infra.Repo.all(queryable)}
  end

  defp fetch_values(queryable, repo, strategy_opts) do
    case repo.all(queryable, strategy_opts) do
      values when is_list(values) -> {:ok, values}
      {:error, _} = error -> error
    end
  end

  defp stringify(nil), do: ""
  defp stringify(value) when is_binary(value), do: value
  defp stringify(value), do: to_string(value)

  defp filter_op(%{op: op}), do: Filter.parse_op(op)
  defp filter_op(%{"op" => op}), do: Filter.parse_op(op)
  defp filter_op(_), do: {:error, :invalid_op}
end
