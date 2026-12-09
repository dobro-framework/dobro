defmodule Dobro.Domain.ValueObject.Helpers do
  @moduledoc """
  Casting, loading, and comparison helpers for value objects.
  """

  alias Dobro.Domain.ValueObject.State
  alias Dobro.Pipeline
  alias Dobro.Schema.Input

  import Dobro.Pipeline
  import Dobro.State

  @doc """
  Initialises a value-object pipeline from raw input.

  String keys are accepted (e.g. a value object read back from a `jsonb`
  column) and matched to the value object's fields.
  """
  def transition(value_object_module, input, state \\ %State{}) do
    config = %{schema_module: value_object_module}

    Pipeline.new(state: state, input: Input.normalize(input), config: config)
  end

  @doc """
  Loads a persisted value into a value object struct without running validations or invariants.
  """
  def load(_value_object_module, nil), do: {:ok, nil}

  def load(value_object_module, %{__struct__: value_object_module} = value), do: {:ok, value}

  def load(value_object_module, %{} = input) do
    transition(value_object_module, input)
    |> hydrate_all()
    |> case do
      %{errors: []} = pipeline ->
        {:ok, Dobro.Schema.loaded_struct(value_object_module, pipeline.state.value)}

      %{errors: errors} ->
        {:error, errors}
    end
  end

  def load(value_object_module, value) when is_binary(value) do
    if singular_value_object?(value_object_module) do
      load(value_object_module, %{value: value})
    else
      {:error, :invalid_load_input}
    end
  end

  @doc "Loads a persisted value, raising when hydration fails."
  def load!(value_object_module, value) do
    case load(value_object_module, value) do
      {:ok, result} -> result
      {:error, error} -> raise "Failed to load value object: #{inspect(error)}"
    end
  end

  @doc """
  Casts input into a value object, returning `{:ok, struct}` or `{:error, errors}`.

  It starts from the fields' defaults, as a contract does, so validations and
  invariants see every field: one the input leaves out is its default (or nil).
  A `blank_as_nil` value object answers `{:ok, nil}` for blank input; else
  its `prepare:` shapes the input first.
  """
  def new(value_object_module, %{} = input) do
    input = Input.normalize(input)

    if blank_input?(value_object_module, input) do
      {:ok, nil}
    else
      defaults = %State{value: Map.from_struct(struct(value_object_module))}

      transition(value_object_module, prepare(value_object_module, input), defaults)
      |> assign_all()
      |> then(&cast(value_object_module, &1))
    end
  end

  @doc "Validates and materialises a value object from an in-progress pipeline."
  def cast(value_object_module, %Pipeline{} = pipeline) do
    pipeline
    |> compute_all()
    |> validate(value_object_module.__schema__())
    |> precondition(fn state, _input -> value_object_module.check_invariants(state) end)
    |> bind(fn pipeline ->
      put_in(pipeline.state, %{
        pipeline.state
        | value: struct(value_object_module, pipeline.state.value)
      })
    end)
    |> finalize(:value)
  end

  @doc "A value object's string: its `to_string:` function's, else its value stringified."
  def to_string(value_object_module, vo) do
    # An entity shares this implementation and has no `to_string:`.
    ref =
      if function_exported?(value_object_module, :__to_string__, 0),
        do: value_object_module.__to_string__()

    case ref do
      nil ->
        stringify(value_object_module.value(vo))

      ref ->
        Dobro.Schema.FunctionRef.call(ref, value_object_module, [vo], option: "to_string:")
    end
  end

  @doc "Formats a value object's extracted data for string conversion."
  @spec stringify(term()) :: String.t()
  def stringify(value) when is_binary(value), do: value
  def stringify(value) when is_integer(value), do: Integer.to_string(value)
  def stringify(value) when is_float(value), do: Float.to_string(value)
  def stringify(value) when is_atom(value), do: Atom.to_string(value)
  def stringify(value) when is_list(value), do: Enum.map_join(value, ",", &stringify/1)
  def stringify(value), do: inspect(value, structs: false)

  @doc "Returns the value object's field map, or `nil` when the value object is nil."
  def value(%_{} = vo), do: Map.from_struct(vo)
  def value(nil), do: nil

  @doc "Compares two value objects of the same type by their field maps."
  def equal?(%{__struct__: mod} = a, %{__struct__: mod} = b), do: value(a) == value(b)

  defp prepare(value_object_module, input) do
    case value_object_module.__prepare__() do
      nil ->
        input

      ref ->
        Dobro.Schema.FunctionRef.call(ref, value_object_module, [input], option: "prepare:")
    end
  end

  # Every field the input could set is blank, for a `blank_as_nil` value object.
  defp blank_input?(value_object_module, input) do
    blank_as_nil?(value_object_module) and
      blank_fields?(value_object_module, Input.normalize(input))
  end

  defp blank_fields?(value_object_module, input) do
    Enum.all?(value_object_module.__schema__(), fn {field, {type, opts}} ->
      Keyword.has_key?(opts, :computed) or blank_value?(Map.get(input, field), type, opts)
    end)
  end

  defp blank_as_nil?(type) do
    Dobro.Schema.Modules.elixir?(type) and Code.ensure_loaded?(type) and
      function_exported?(type, :__blank_as_nil__, 0) and type.__blank_as_nil__()
  end

  defp blank_value?(nil, _type, _opts), do: true
  defp blank_value?("", _type, _opts), do: true
  defp blank_value?([], _type, _opts), do: true

  defp blank_value?(value, _type, opts) when is_binary(value),
    do: Keyword.get(opts, :trim, false) and String.trim(value) == ""

  defp blank_value?(%{} = value, type, _opts) when not is_struct(value) or is_struct(value, type),
    do: blank_input?(type, value)

  defp blank_value?(_value, _type, _opts), do: false

  defp singular_value_object?(type) do
    Dobro.Schema.Modules.elixir?(type) and Code.ensure_loaded?(type) and
      function_exported?(type, :singular?, 0) and type.singular?()
  end
end
