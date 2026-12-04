defmodule Dobro.Domain.Entity.Helpers do
  @moduledoc """
  Casting, loading, and identity comparison helpers for entities.
  """

  alias Dobro.Domain.Entity.State
  alias Dobro.Pipeline

  import Dobro.Pipeline
  import Dobro.State

  @doc """
  Initialises an entity pipeline from raw input, normalised as a value
  object's is (a struct becomes a map, string keys from `jsonb` or an event
  become atoms), so an entity loads from stored JSON too.
  """
  def transition(entity_module, input, state \\ %State{}) do
    config = %{schema_module: entity_module}

    Pipeline.new(state: state, input: Dobro.Schema.Input.normalize(input), config: config)
  end

  @doc """
  Loads a persisted value into an entity struct without running validations or invariants.
  """
  def load(_entity_module, nil), do: {:ok, nil}

  def load(entity_module, %{__struct__: entity_module} = value), do: {:ok, value}

  def load(entity_module, %{} = input) do
    transition(entity_module, input)
    |> hydrate_all()
    |> case do
      %{errors: []} = pipeline ->
        {:ok, Dobro.Schema.loaded_struct(entity_module, pipeline.state.value)}

      %{errors: errors} ->
        {:error, errors}
    end
  end

  def load(_entity_module, _value), do: {:error, :invalid_load_input}

  @doc "Loads a persisted value, raising when hydration fails."
  def load!(entity_module, value) do
    case load(entity_module, value) do
      {:ok, result} -> result
      {:error, error} -> raise "Failed to load entity: #{inspect(error)}"
    end
  end

  @doc """
  Casts input into an entity, returning `{:ok, struct}` or `{:error, errors}`.

  It starts from the fields' defaults, as a contract does, so validations and
  invariants see every field: one the input leaves out is its default (or nil).
  """
  def new(entity_module, %{} = input) do
    identity_field = entity_module.__identity_field__()
    defaults = %State{value: Map.from_struct(struct(entity_module))}

    # Identity is immutable for assign/2, but may be set once on create via hydrate.
    transition(entity_module, input, defaults)
    |> assign_all()
    |> hydrate([identity_field])
    |> then(&cast(entity_module, &1))
  end

  @doc "Validates and materialises an entity from an in-progress pipeline."
  def cast(entity_module, %Pipeline{} = pipeline) do
    pipeline
    |> compute_all()
    |> validate(entity_module.__schema__())
    |> precondition(fn state, _input -> entity_module.check_invariants(state) end)
    |> bind(fn pipeline ->
      put_in(pipeline.state, %{
        pipeline.state
        | value: struct(entity_module, pipeline.state.value)
      })
    end)
    |> finalize(:value)
  end

  @doc "Returns the entity's field map, or `nil` when the entity is nil."
  def value(%_{} = entity), do: Map.from_struct(entity)
  def value(nil), do: nil

  @doc "Compares two entities of the same type by their identity field."
  def equal?(%{__struct__: mod} = a, %{__struct__: mod} = b) do
    field = mod.__identity_field__()
    Map.get(a, field) == Map.get(b, field) and not is_nil(Map.get(a, field))
  end

  def equal?(_, _), do: false

  @doc "Returns the entity's identity value."
  def identity(%{__struct__: mod} = entity) do
    Map.fetch!(entity, mod.__identity_field__())
  end

  @doc false
  # Ids for an entity and the entities nested in it: `:missing` fills those
  # without one, `:all` replaces every one.
  def number(nil, _mode), do: nil
  def number(entities, mode) when is_list(entities), do: Enum.map(entities, &number(&1, mode))

  def number(%module{} = entity, mode) do
    entity = put_identity(entity, module, mode)

    Enum.reduce(module.__schema__(), entity, fn {field, {type, _opts}}, entity ->
      if entity_type?(type) do
        Map.update!(entity, field, &number(&1, mode))
      else
        entity
      end
    end)
  end

  defp put_identity(entity, module, mode) do
    identity = module.__identity_field__()

    case module.__schema__(identity) do
      {:uuid, _opts} ->
        if mode == :all or is_nil(Map.get(entity, identity)),
          do: Map.put(entity, identity, Dobro.Domain.Id.generate()),
          else: entity

      _ ->
        entity
    end
  end

  defp entity_type?(%Dobro.Schema.ListOf{of_type: type}), do: entity_type?(type)
  defp entity_type?(%Dobro.Schema.NonNull{of_type: type}), do: entity_type?(type)

  defp entity_type?(type) when is_atom(type) and not is_nil(type) do
    Dobro.Schema.Modules.elixir?(type) and Code.ensure_loaded?(type) and
      function_exported?(type, :__identity_field__, 0)
  end

  defp entity_type?(_type), do: false
end
