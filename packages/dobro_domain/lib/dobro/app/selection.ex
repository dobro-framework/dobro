defmodule Dobro.App.Selection do
  @moduledoc """
  Normalized field selection for query results.

  Produced by GraphQL (or other transports) and consumed by read repositories.
  When `nil`, repositories fetch all declared fields.
  """

  use TypedStruct

  alias Dobro.Schema.{ListOf, NonNull, OneOf, OneOfBy, Types}

  typedstruct do
    field(:fields, MapSet.t(), default: MapSet.new())
    field(:associations, %{optional(atom()) => t()}, default: %{})
    # Pagination meta fields requested by GraphQL. Empty does not skip COUNT —
    # list queries always compute total_count unless spec.count is :skip.
    field(:meta_fields, MapSet.t(), default: MapSet.new())
  end

  @doc """
  A selection of `fields`: field names, and `{association, fields}` for what
  to read of an association, e.g. `[:id, :name, tenant: [:id, :name]]`.

  For a caller narrowing a read it makes itself (see
  `Dobro.App.ExecutionContext.selecting/2`); GraphQL builds its own.
  """
  @spec new([atom() | {atom(), list()}]) :: t()
  def new(fields) when is_list(fields) do
    Enum.reduce(fields, %__MODULE__{}, fn
      {association, nested}, acc when is_atom(association) and is_list(nested) ->
        %{acc | associations: Map.put(acc.associations, association, new(nested))}

      field, acc when is_atom(field) ->
        %{acc | fields: MapSet.put(acc.fields, field)}
    end)
  end

  @doc "True when a GraphQL list selection requested total_count or total_pages."
  @spec total_count_selected?(t() | nil) :: boolean()
  def total_count_selected?(nil), do: true

  def total_count_selected?(%__MODULE__{meta_fields: meta}) do
    MapSet.member?(meta, :total_count) or MapSet.member?(meta, :total_pages)
  end

  @doc "Returns all fields when selection is nil."
  def selected_fields(nil, all_fields), do: MapSet.new(all_fields)

  def selected_fields(%__MODULE__{fields: %MapSet{} = fields}, all_fields) do
    if MapSet.size(fields) > 0, do: fields, else: MapSet.new(all_fields)
  end

  @doc """
  Builds a selection from a normalized projection map and result contract module.

  A selected OneOfBy brings the field that chooses its member (its
  controller, e.g. a list item's `kind` for its `attrs`): without it the
  value cannot be read, whether or not the caller asked for the controller.
  A oneof result (or association) is read by its members' fields together.
  """
  @spec from_projection(map(), module()) :: t()
  def from_projection(projected, result_module) do
    schema = result_schema(result_module)

    fields =
      projected
      |> scalar_fields(schema)
      |> MapSet.union(one_of_by_controllers(projected, schema))

    associations = association_fields(projected, schema)
    %__MODULE__{fields: fields, associations: associations}
  end

  # A oneof's members' fields, together, whether a discriminator or a sibling
  # field chooses the member: a transport selects each member's own fields
  # (GraphQL by fragment) beside the shared ones.
  defp result_schema(result_module) do
    cond do
      OneOf.one_of?(result_module) -> members_schema(result_module.__one_of_types__())
      OneOfBy.one_of_by?(result_module) -> members_schema(result_module.__one_of_by_types__())
      true -> result_module.__schema__()
    end
  end

  defp members_schema(members) do
    members
    |> Enum.flat_map(& &1.__schema__())
    |> Enum.uniq_by(fn {name, _} -> name end)
  end

  defp one_of_by_controllers(projected, schema) do
    for {name, {type, _}} <- schema,
        Map.get(projected, name) != nil,
        controller = one_of_by_controller(type),
        into: MapSet.new(),
        do: controller
  end

  defp one_of_by_controller(%OneOfBy{controller_field: controller}), do: controller
  defp one_of_by_controller(%ListOf{of_type: of_type}), do: one_of_by_controller(of_type)
  defp one_of_by_controller(%NonNull{of_type: of_type}), do: one_of_by_controller(of_type)

  defp one_of_by_controller(type) when is_atom(type) do
    if OneOfBy.one_of_by?(type), do: type.__one_of_by__().controller_field
  end

  defp one_of_by_controller(_), do: nil

  defp scalar_fields(projected, schema) do
    selected =
      schema
      |> Enum.filter(fn {name, _} -> scalar_type?(schema, name) end)
      |> Enum.reduce(MapSet.new(), fn {name, _}, acc ->
        case Map.get(projected, name) do
          nil -> acc
          _ -> MapSet.put(acc, name)
        end
      end)

    if MapSet.size(selected) == 0 do
      schema
      |> Enum.filter(fn {name, _} -> scalar_type?(schema, name) end)
      |> Enum.map(fn {name, _} -> name end)
      |> MapSet.new()
    else
      selected
    end
  end

  defp association_fields(projected, schema) do
    Enum.reduce(schema, %{}, fn {name, {type, _}}, acc ->
      if association_type?(type) do
        case Map.get(projected, name) do
          nested when is_map(nested) ->
            Map.put(acc, name, from_projection(nested, association_module(type)))

          _ ->
            acc
        end
      else
        acc
      end
    end)
  end

  defp scalar_type?(schema, name) do
    case Keyword.get(schema, name) do
      {type, _} -> not association_type?(type)
      _ -> true
    end
  end

  # list_of(scalar) stays a scalar; list_of(contract/module) is an association
  # (preload / nested GraphQL selection), same as a singular nested contract.
  defp association_type?(%ListOf{of_type: of_type}), do: association_type?(unwrap_type(of_type))

  defp association_type?(%NonNull{of_type: of_type}), do: association_type?(of_type)

  defp association_type?(type) when is_atom(type) do
    cond do
      Types.type_exists?(type) -> false
      # Enums are leaf scalars; without this they look like unknown modules and are
      # dropped when GraphQL selects them as leaves (breaking OneOfBy controllers).
      enum_type?(type) -> false
      true -> true
    end
  end

  defp association_type?(_), do: false

  defp association_module(%ListOf{of_type: of_type}), do: association_module(unwrap_type(of_type))
  defp association_module(%NonNull{of_type: of_type}), do: association_module(of_type)
  defp association_module(type) when is_atom(type), do: type

  defp unwrap_type(%NonNull{of_type: of_type}), do: of_type
  defp unwrap_type(type), do: type

  defp enum_type?(type) do
    Dobro.Enum.enum?(type)
  end
end
