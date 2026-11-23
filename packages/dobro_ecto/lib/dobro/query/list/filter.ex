defmodule Dobro.Query.List.Filter do
  @moduledoc """
  Flop-compatible filter operators for `Dobro.Query.List`.
  """

  import Ecto.Query

  alias Dobro.Infra.Data.Query.Spec

  @flop_ops [
    :==,
    :!=,
    :=~,
    :empty,
    :not_empty,
    :<=,
    :<,
    :>=,
    :>,
    :in,
    :not_in,
    :contains,
    :not_contains,
    :like,
    :not_like,
    :like_and,
    :like_or,
    :ilike,
    :not_ilike,
    :ilike_and,
    :ilike_or,
    :starts_with,
    :ends_with
  ]

  @pattern_ops [
    :like,
    :not_like,
    :like_and,
    :like_or,
    :ilike,
    :not_ilike,
    :ilike_and,
    :ilike_or,
    :=~,
    :starts_with,
    :ends_with
  ]

  @unmatchable :__dobro_unmatchable_filter__

  @doc "Returns true when `op` is a supported Flop operator."
  @spec valid_op?(term()) :: boolean()
  def valid_op?(op), do: match?({:ok, _}, parse_op(op))

  @doc "Parses a client filter operator into an internal Flop-compatible atom."
  @spec parse_op(term()) :: {:ok, atom()} | {:error, :invalid_op}
  def parse_op(op) when is_atom(op) do
    if op in @flop_ops, do: {:ok, op}, else: {:error, :invalid_op}
  end

  def parse_op(op) when is_binary(op) do
    op
    |> String.trim()
    |> String.downcase()
    |> parse_op_string()
  end

  def parse_op(_), do: {:error, :invalid_op}

  defp parse_op_string("=="), do: {:ok, :==}
  defp parse_op_string("="), do: {:ok, :==}
  defp parse_op_string("eq"), do: {:ok, :==}
  defp parse_op_string("!="), do: {:ok, :!=}
  defp parse_op_string("=~"), do: {:ok, :=~}
  defp parse_op_string("empty"), do: {:ok, :empty}
  defp parse_op_string("not_empty"), do: {:ok, :not_empty}
  defp parse_op_string("<="), do: {:ok, :<=}
  defp parse_op_string("<"), do: {:ok, :<}
  defp parse_op_string(">="), do: {:ok, :>=}
  defp parse_op_string(">"), do: {:ok, :>}
  defp parse_op_string("in"), do: {:ok, :in}
  defp parse_op_string("not_in"), do: {:ok, :not_in}
  defp parse_op_string("contains"), do: {:ok, :contains}
  defp parse_op_string("not_contains"), do: {:ok, :not_contains}
  defp parse_op_string("like"), do: {:ok, :like}
  defp parse_op_string("not_like"), do: {:ok, :not_like}
  defp parse_op_string("like_and"), do: {:ok, :like_and}
  defp parse_op_string("like_or"), do: {:ok, :like_or}
  defp parse_op_string("ilike"), do: {:ok, :ilike}
  defp parse_op_string("not_ilike"), do: {:ok, :not_ilike}
  defp parse_op_string("ilike_and"), do: {:ok, :ilike_and}
  defp parse_op_string("ilike_or"), do: {:ok, :ilike_or}
  defp parse_op_string("starts_with"), do: {:ok, :starts_with}
  defp parse_op_string("ends_with"), do: {:ok, :ends_with}
  defp parse_op_string(_), do: {:error, :invalid_op}

  @doc "Applies a filter to a queryable for the given field source."
  @spec apply(Ecto.Queryable.t(), term(), atom(), term()) :: Ecto.Queryable.t()
  def apply(queryable, source, op, value) do
    where(queryable, ^dynamic_condition(source, op, value))
  end

  @doc "Sentinel filter value that never matches a row."
  @spec unmatchable() :: atom()
  def unmatchable, do: @unmatchable

  @doc "Builds an Ecto dynamic for a field source + operator + value."
  @spec dynamic_condition(term(), atom(), term()) :: term()
  def dynamic_condition(_source, _op, @unmatchable), do: dynamic(false)

  def dynamic_condition({:column, binding, column}, op, value) do
    field = dynamic([{^binding, row}], field(row, ^column))
    condition(field, op, value)
  end

  def dynamic_condition({:join, join, column}, op, value) do
    field = dynamic([{^join, row}], field(row, ^column))
    condition(field, op, value)
  end

  def dynamic_condition({:expr, expr}, op, value) do
    condition(Spec.resolve_expr(expr), op, value)
  end

  def dynamic_condition({:join_expr, _join, expr}, op, value) do
    condition(Spec.resolve_expr(expr), op, value)
  end

  @doc """
  Casts a filter value to the Ecto field type.

  GraphQL/API filter values arrive as strings (`Dobro.App.Types.Filter`), so
  integer/id/boolean/etc. columns need casting before the DB sees them.

  Pattern operators (`ilike`, `like`, …) keep the value as a string — they
  compare against the column cast to text, so Contains works on id columns.

  Equality operators dump the cast value (so `Ecto.Enum` atoms become the
  strings Postgres stores) before they are bound as query parameters.
  """
  @spec cast_value(Ecto.Type.t() | nil, atom(), term()) ::
          {:ok, term()} | {:error, :invalid_filter_value}
  def cast_value(_type, op, value) when op in [:empty, :not_empty], do: {:ok, value}

  def cast_value(_type, op, value) when op in @pattern_ops, do: {:ok, to_string_value(value)}

  def cast_value(nil, _op, value), do: {:ok, value}

  def cast_value(type, op, value) when op in [:in, :not_in] do
    value
    |> list_value()
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case cast_one(type, item) do
        {:ok, casted} -> {:cont, {:ok, [casted | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  def cast_value(type, _op, value), do: cast_one(type, value)

  defp cast_one(type, value) do
    with {:ok, casted} <- cast_type(type, value),
         {:ok, dumped} <- dump_type(type, casted) do
      {:ok, dumped}
    else
      :error -> {:error, :invalid_filter_value}
    end
  end

  defp cast_type(type, value) do
    case Ecto.Type.cast(type, value) do
      {:ok, casted} -> {:ok, casted}
      _ -> :error
    end
  end

  defp dump_type(type, value) do
    case Ecto.Type.dump(type, value) do
      {:ok, dumped} -> {:ok, dumped}
      _ -> :error
    end
  end

  defp to_string_value(nil), do: ""
  defp to_string_value(value) when is_binary(value), do: value
  defp to_string_value(value), do: to_string(value)

  defp condition(field, :==, value), do: dynamic(^field == ^value)
  defp condition(field, :!=, value), do: dynamic(^field != ^value)
  defp condition(field, :<=, value), do: dynamic(^field <= ^value)
  defp condition(field, :<, value), do: dynamic(^field < ^value)
  defp condition(field, :>=, value), do: dynamic(^field >= ^value)
  defp condition(field, :>, value), do: dynamic(^field > ^value)

  defp condition(field, :in, value) do
    dynamic(^field in ^list_value(value))
  end

  defp condition(field, :not_in, value) do
    dynamic(^field not in ^list_value(value))
  end

  defp condition(field, :contains, value) do
    dynamic(fragment("? = ANY(?)", ^value, ^field))
  end

  defp condition(field, :not_contains, value) do
    dynamic(not fragment("? = ANY(?)", ^value, ^field))
  end

  defp condition(field, :empty, value) do
    if parse_boolean(value), do: dynamic(is_nil(^field)), else: dynamic(not is_nil(^field))
  end

  defp condition(field, :not_empty, value) do
    if parse_boolean(value), do: dynamic(not is_nil(^field)), else: dynamic(is_nil(^field))
  end

  defp condition(field, :like, value) do
    pattern = like_pattern(value, :contains)
    dynamic(like(fragment("(?)::text", ^field), ^pattern))
  end

  defp condition(field, :not_like, value) do
    pattern = like_pattern(value, :contains)
    dynamic(not like(fragment("(?)::text", ^field), ^pattern))
  end

  defp condition(field, :ilike, value) do
    pattern = like_pattern(value, :contains)
    dynamic(ilike(fragment("(?)::text", ^field), ^pattern))
  end

  defp condition(field, :not_ilike, value) do
    pattern = like_pattern(value, :contains)
    dynamic(not ilike(fragment("(?)::text", ^field), ^pattern))
  end

  defp condition(field, :=~, value) do
    pattern = like_pattern(value, :contains)
    dynamic(ilike(fragment("(?)::text", ^field), ^pattern))
  end

  defp condition(field, :starts_with, value) do
    pattern = like_pattern(value, :starts_with)
    dynamic(like(fragment("(?)::text", ^field), ^pattern))
  end

  defp condition(field, :ends_with, value) do
    pattern = like_pattern(value, :ends_with)
    dynamic(like(fragment("(?)::text", ^field), ^pattern))
  end

  defp condition(field, :like_and, value) do
    terms(value)
    |> Enum.reduce(dynamic(true), fn term, acc ->
      pattern = like_pattern(term, :contains)
      dynamic(^acc and like(fragment("(?)::text", ^field), ^pattern))
    end)
  end

  defp condition(field, :like_or, value) do
    terms(value)
    |> Enum.reduce(dynamic(false), fn term, acc ->
      pattern = like_pattern(term, :contains)
      dynamic(^acc or like(fragment("(?)::text", ^field), ^pattern))
    end)
  end

  defp condition(field, :ilike_and, value) do
    terms(value)
    |> Enum.reduce(dynamic(true), fn term, acc ->
      pattern = like_pattern(term, :contains)
      dynamic(^acc and ilike(fragment("(?)::text", ^field), ^pattern))
    end)
  end

  defp condition(field, :ilike_or, value) do
    terms(value)
    |> Enum.reduce(dynamic(false), fn term, acc ->
      pattern = like_pattern(term, :contains)
      dynamic(^acc or ilike(fragment("(?)::text", ^field), ^pattern))
    end)
  end

  defp list_value(value) when is_list(value), do: value

  defp list_value(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, list} when is_list(list) -> list
      _ -> value |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
    end
  end

  defp list_value(value), do: List.wrap(value)

  defp terms(value) when is_list(value), do: value
  defp terms(value) when is_binary(value), do: String.split(value, ~r/\s+/, trim: true)
  defp terms(value), do: String.split(to_string_value(value), ~r/\s+/, trim: true)

  defp parse_boolean(value) when value in [true, "true", "1", 1], do: true
  defp parse_boolean(_), do: false

  defp like_pattern(value, kind), do: like_pattern_string(to_string_value(value), kind)

  defp like_pattern_string(value, :contains) do
    "%#{escape_like(value)}%"
  end

  defp like_pattern_string(value, :starts_with) do
    "#{escape_like(value)}%"
  end

  defp like_pattern_string(value, :ends_with) do
    "%#{escape_like(value)}"
  end

  defp escape_like(value) when is_binary(value) do
    String.replace(value, ["%", "_", "\\"], fn
      "\\" -> "\\\\"
      char -> "\\#{char}"
    end)
  end

  # A query's filters, shared by `Dobro.Query.List` and `Dobro.Query.Facet`.

  @doc """
  Casts each filter's value to its field's type (`spec.types`, else the
  column's). A value that does not cast matches nothing.
  """
  def cast_filter_values(%{filters: filters} = params, spec) when is_list(filters) do
    casted = Enum.map(filters, &cast_filter_value(&1, spec))
    {:ok, %{params | filters: casted}}
  end

  def cast_filter_values(params, _spec), do: {:ok, params}

  # Always succeeds: invalid ops/fields pass through; bad values become unmatchable.
  defp cast_filter_value(filter, spec) do
    field = field_key(filter)

    with {:ok, op} <- filter_op(filter),
         {:ok, source} <- Map.fetch(spec.fields, field),
         type = Map.get(spec.types, field) || ecto_type(spec, source),
         {:ok, value} <- cast_value(type, op, filter_value(filter)) do
      put_filter_value(filter, value)
    else
      :error ->
        filter

      {:error, :invalid_op} ->
        filter

      {:error, :invalid_filter_value} ->
        # e.g. Equals "abc" on an :id column — match nothing rather than fail the query
        put_filter_value(filter, unmatchable())
    end
  end

  defp ecto_type(%Spec{schema: schema}, {:column, _binding, column}) do
    schema.__schema__(:type, column)
  end

  defp ecto_type(%Spec{joins: joins}, {:join, join_name, column}) do
    case Enum.find(joins, &(&1.name == join_name)) do
      %{schema: schema} -> schema.__schema__(:type, column)
      nil -> nil
    end
  end

  defp ecto_type(_spec, {:expr, _}), do: nil
  defp ecto_type(_spec, {:join_expr, _, _}), do: nil

  defp put_filter_value(%{} = filter, value) when is_map_key(filter, :value),
    do: %{filter | value: value}

  defp put_filter_value(%{} = filter, value) when is_map_key(filter, "value"),
    do: Map.put(filter, "value", value)

  defp put_filter_value(filter, value), do: Map.put(filter, :value, value)

  @doc "Applies the filters, joined by `filter_logic` (`and` by default)."
  def apply_filters(queryable, spec, %{filters: filters} = params) when is_list(filters) do
    case filter_logic(params) do
      :or -> apply_or_filters(queryable, spec, filters)
      :and -> Enum.reduce(filters, queryable, &apply_filter(&2, spec, &1))
    end
  end

  def apply_filters(queryable, _, _), do: queryable

  defp filter_logic(params) do
    params
    |> Map.get(:filter_logic, Map.get(params, "filter_logic", "and"))
    |> normalize_filter_logic()
  end

  defp normalize_filter_logic(logic) when logic in [:or, :OR, "or", "OR", "Or"], do: :or
  defp normalize_filter_logic(logic) when logic in [:and, :AND, "and", "AND", "And"], do: :and
  defp normalize_filter_logic(_), do: :and

  defp apply_or_filters(queryable, spec, filters) do
    dynamics =
      filters
      |> Enum.map(&filter_dynamic(spec, &1))
      |> Enum.reject(&is_nil/1)

    case dynamics do
      [] ->
        queryable

      [only] ->
        where(queryable, ^only)

      [first | rest] ->
        combined = Enum.reduce(rest, first, fn dynamic, acc -> dynamic(^acc or ^dynamic) end)
        where(queryable, ^combined)
    end
  end

  defp filter_dynamic(spec, filter) do
    field = field_key(filter)

    with {:ok, op} <- filter_op(filter),
         {:ok, source} <- Map.fetch(spec.fields, field) do
      dynamic_condition(source, op, filter_value(filter))
    else
      _ -> nil
    end
  end

  defp apply_filter(queryable, spec, filter) do
    field = field_key(filter)

    with {:ok, op} <- filter_op(filter),
         {:ok, source} <- Map.fetch(spec.fields, field) do
      apply(queryable, source, op, filter_value(filter))
    else
      _ -> queryable
    end
  end

  @doc "The spec field a filter names: an existing atom, else the string as given."
  def field_key(filter), do: filter |> field_name() |> normalize_field_name()

  @doc false
  def normalize_field_name(field) when is_atom(field), do: field

  def normalize_field_name(field) when is_binary(field) do
    field
    |> Macro.underscore()
    |> String.to_existing_atom()
  rescue
    ArgumentError -> field
  end

  defp field_name(%{field: field}), do: field
  defp field_name(%{"field" => field}), do: field

  defp filter_op(%{op: op}), do: parse_op(op)
  defp filter_op(%{"op" => op}), do: parse_op(op)
  defp filter_op(_), do: {:error, :invalid_op}

  defp filter_value(%{value: value}), do: value
  defp filter_value(%{"value" => value}), do: value
end
