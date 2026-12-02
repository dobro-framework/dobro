defmodule Dobro.Schema.Types do
  @moduledoc """
  Built-in primitive schema types implementing `Dobro.Schema.Type`.
  """

  alias Dobro.Schema.Types

  @types %{
    string: Types.String,
    integer: Types.Integer,
    float: Types.Float,
    decimal: Types.Decimal,
    date: Types.Date,
    datetime: Types.DateTime,
    map: Types.Map,
    any: Types.Any,
    id: Types.Integer,
    uuid: Types.Uuid,
    boolean: Types.Boolean
  }

  def types, do: Map.keys(@types)

  def type_exists?(type_atom) when is_atom(type_atom) do
    Map.has_key?(@types, type_atom)
  end

  def type_module(type_atom) when is_atom(type_atom) do
    Map.fetch!(@types, type_atom)
  end

  defmodule String do
    @moduledoc """
    String type
    """

    @behaviour Dobro.Schema.Type

    @compile {:no_warn_undefined, [ExPhoneNumber]}

    @impl true
    def new(value), do: to_string(value)

    @impl true
    def validate(value, :presence) when value == "",
      do: {:error, :required}

    def validate(_, :presence), do: :ok

    def validate(value, :phone_number) do
      if phone_number_validation_available?() do
        validate_phone_number(value)
      else
        :ok
      end
    end

    def validate(value, {:format, regex}) do
      regex = if is_binary(regex), do: Regex.compile!(regex), else: regex

      if is_binary(value) and Regex.match?(regex, value),
        do: :ok,
        else: {:error, :invalid_format}
    end

    def validate(value, {:min_length, min}) do
      if Elixir.String.length(value) >= min,
        do: :ok,
        else: {:error, :invalid_length}
    end

    def validate(_value, _validator), do: :ok

    defp validate_phone_number(value) do
      case ExPhoneNumber.parse(value, "") do
        {:ok, parsed} ->
          if ExPhoneNumber.is_valid_number?(parsed) do
            :ok
          else
            {:error, :invalid_format}
          end

        {:error, _} ->
          {:error, :invalid_format}
      end
    end

    defp phone_number_validation_available? do
      Code.ensure_loaded?(ExPhoneNumber) and function_exported?(ExPhoneNumber, :parse, 2)
    end
  end

  defmodule Integer do
    @moduledoc """
    Integer type (also `:id`, an integer key of a record owned elsewhere).

    Strict: an integer, or a string that is a whole integer ("12", not "12abc"
    and not a UUID). Anything else is refused as `:invalid` (`cast/1`), never
    read up to its first non-digit.
    """

    @behaviour Dobro.Schema.Type

    @impl true
    def cast(nil), do: {:ok, nil}
    def cast(value) when is_integer(value), do: {:ok, value}

    def cast(value) when is_binary(value) do
      case Elixir.String.trim(value) do
        "" ->
          {:ok, nil}

        trimmed ->
          case Elixir.Integer.parse(trimmed) do
            {integer, ""} -> {:ok, integer}
            _ -> :error
          end
      end
    end

    def cast(_value), do: :error

    @impl true
    def new(value) do
      case cast(value) do
        {:ok, integer} -> integer
        :error -> nil
      end
    end

    @impl true
    def validate(value, {:min, min}) when is_integer(value),
      do: if(value >= min, do: :ok, else: {:error, :too_small})

    def validate(value, {:max, max}) when is_integer(value),
      do: if(value <= max, do: :ok, else: {:error, :too_large})

    def validate(_value, _validator), do: :ok
  end

  defmodule Uuid do
    @moduledoc """
    UUID type (`:uuid`), the identity of a record its app owns.

    Strict: only a canonical UUID string (8-4-4-4-12 hex digits), kept in
    lower case. Anything else is refused as `:invalid` (`cast/1`). Projects to
    GraphQL `ID`; schemas store it as `Ecto.UUID`.
    """

    @behaviour Dobro.Schema.Type

    @canonical ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

    @impl true
    def cast(nil), do: {:ok, nil}

    def cast(value) when is_binary(value) do
      case value |> Elixir.String.trim() |> Elixir.String.downcase() do
        "" ->
          {:ok, nil}

        uuid ->
          if Regex.match?(@canonical, uuid), do: {:ok, uuid}, else: :error
      end
    end

    def cast(_value), do: :error

    @impl true
    def new(value) do
      case cast(value) do
        {:ok, uuid} -> uuid
        :error -> nil
      end
    end

    @impl true
    def validate(_value, _validator), do: :ok
  end

  defmodule Boolean do
    @moduledoc """
    Boolean type
    """

    @behaviour Dobro.Schema.Type

    @impl true
    def new(value) when is_boolean(value), do: value
    def new(_), do: nil

    @impl true
    def validate(_value, _validator), do: :ok
  end

  defmodule Float do
    @moduledoc """
    Float type
    """

    @behaviour Dobro.Schema.Type

    @impl true
    @spec new(binary()) :: nil | float()
    def new(value) do
      case Elixir.Float.parse(value) do
        :error -> nil
        {value, _} -> value
      end
    end

    @impl true
    def validate(_value, _validator), do: :ok
  end

  defmodule Decimal do
    @moduledoc """
    Decimal type, for exact amounts such as money: a `Decimal`, from a
    `Decimal`, a number, or a numeric string (as JSON and GraphQL send it).
    """

    @behaviour Dobro.Schema.Type

    @impl true
    def new(nil), do: nil
    def new(%Elixir.Decimal{} = value), do: value
    def new(value) when is_integer(value), do: Elixir.Decimal.new(value)
    def new(value) when is_float(value), do: Elixir.Decimal.from_float(value)

    def new(value) when is_binary(value) do
      case Elixir.Decimal.parse(Elixir.String.trim(value)) do
        {decimal, ""} -> decimal
        _ -> nil
      end
    end

    def new(_), do: nil

    @impl true
    def validate(%Elixir.Decimal{} = value, {:min, min}) do
      if Elixir.Decimal.compare(value, Elixir.Decimal.new(min)) == :lt,
        do: {:error, :too_small},
        else: :ok
    end

    def validate(%Elixir.Decimal{} = value, {:max, max}) do
      if Elixir.Decimal.compare(value, Elixir.Decimal.new(max)) == :gt,
        do: {:error, :too_large},
        else: :ok
    end

    # At most `scale` decimal places, ignoring trailing zeros ("1.50" has 1).
    def validate(%Elixir.Decimal{} = value, {:max_scale, scale}) do
      if places(value) <= scale, do: :ok, else: {:error, :too_many_decimal_places}
    end

    def validate(_value, _validator), do: :ok

    defp places(value) do
      case Elixir.Decimal.normalize(value) do
        %Elixir.Decimal{exp: exp} when exp < 0 -> -exp
        _ -> 0
      end
    end
  end

  defmodule Map do
    @moduledoc """
    Map type
    """

    @behaviour Dobro.Schema.Type

    @impl true
    def new(value) when is_map(value), do: value
    def new(_), do: %{}

    @impl true
    def validate(value, :presence) when is_map(value) and map_size(value) > 0, do: :ok
    def validate(_, :presence), do: {:error, :required}
    def validate(_value, _validator), do: :ok
  end

  defmodule Any do
    @moduledoc """
    Opaque value of any shape (scalar, list, or map).

    Prefer `:any` over `:map` when the value is not structurally a map
    (e.g. dependency predicate values, untyped AttrJson bags). Transports
    may encode this as JSON (e.g. GraphQL `Json` scalar).
    """

    @behaviour Dobro.Schema.Type

    @impl true
    def new(value), do: value

    @impl true
    def validate(nil, :presence), do: {:error, :required}
    def validate(_, :presence), do: :ok
    def validate(_value, _validator), do: :ok
  end

  defmodule Date do
    @moduledoc """
    Calendar date (no time-of-day).
    """

    @behaviour Dobro.Schema.Type

    @impl true
    def new(nil), do: nil

    def new(%Elixir.Date{} = value), do: value

    def new(%Elixir.DateTime{} = value), do: Elixir.DateTime.to_date(value)

    def new(%NaiveDateTime{} = value), do: NaiveDateTime.to_date(value)

    # Plain maps from accidental Map.from_struct(%Date{}) / JSON round-trips.
    def new(%{year: year, month: month, day: day})
        when is_integer(year) and is_integer(month) and is_integer(day) do
      case Elixir.Date.new(year, month, day) do
        {:ok, date} -> date
        _ -> nil
      end
    end

    def new(value) when is_binary(value) do
      case Elixir.Date.from_iso8601(value) do
        {:ok, date} ->
          date

        _ ->
          # Accept datetime strings by taking the date portion.
          case Elixir.DateTime.from_iso8601(value) do
            {:ok, dt, _offset} -> Elixir.DateTime.to_date(dt)
            _ -> nil
          end
      end
    end

    def new(_), do: nil

    @impl true
    def validate(_value, _validator), do: :ok
  end

  defmodule DateTime do
    @moduledoc """
    DateTime type
    """

    @behaviour Dobro.Schema.Type

    @compile {:no_warn_undefined, [Timex]}

    @date_time_formats [
      "{ISO:Extended}",
      "{YYYY}-{M}-{D} {h24}:{m}:{s}",
      "{D}/{M}/{YYYY} {h24}:{m}"
    ]

    @impl true
    def new(nil), do: nil

    def new(%Elixir.DateTime{} = value), do: value

    def new(%NaiveDateTime{} = value) do
      Elixir.DateTime.from_naive!(value, "Etc/UTC")
    end

    def new(value) when is_binary(value) do
      if timex_available?() do
        parse_with_timex(value)
      else
        parse_with_elixir(value)
      end
    end

    def new(_), do: nil

    @impl true
    def validate(_value, _validator), do: :ok

    defp parse_with_timex(value) do
      @date_time_formats
      |> Enum.find_value(fn fmt ->
        case Timex.parse(value, fmt) do
          {:ok, dt} -> normalize(dt)
          _ -> nil
        end
      end)
    end

    defp parse_with_elixir(value) do
      case Elixir.DateTime.from_iso8601(value) do
        {:ok, dt, _offset} ->
          dt

        _ ->
          case NaiveDateTime.from_iso8601(value) do
            {:ok, ndt} -> Elixir.DateTime.from_naive!(ndt, "Etc/UTC")
            _ -> nil
          end
      end
    end

    defp normalize(%Elixir.DateTime{} = dt), do: dt

    defp normalize(%NaiveDateTime{} = ndt) do
      Elixir.DateTime.from_naive!(ndt, "Etc/UTC")
    end

    defp normalize(_), do: nil

    defp timex_available? do
      Code.ensure_loaded?(Timex) and function_exported?(Timex, :parse, 2)
    end
  end
end
