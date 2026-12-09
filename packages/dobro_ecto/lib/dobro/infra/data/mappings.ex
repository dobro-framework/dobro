defmodule Dobro.Infra.Data.Mappings do
  @moduledoc """
  Declarative domain ↔ schema field and association mappings.

  Used by write repos (via generated mappers) and read repos (result projection).

  ## Field mappings

  Domain fields that live somewhere other than a same-named schema column:

      fields: [
        # renamed column
        display_name: :name,

        # value inside a map/embed column, same key
        abbreviation: {:in, :json_attributes},

        # value inside a map/embed column, different key
        phone: {:in, :json_attributes, :phone_number},

        # one domain VO/map ↔ several flat columns
        next_of_kin:
          {:spread, person_id: :next_of_kin_person_id, relationship: :next_of_kin_relationship}
      ]

  ## Association mappings

  Domain id-lists backed by `has_many` (or similar) join rows:

      associations: [
        role_ids: {:role_links, :role_id}
      ]

  Full associated values (e.g. `list_of` child entities) use a bare assoc name:

      associations: [
        lines: :order_lines
      ]

  Ordered child lists stamp a position column from list index on write
  (default field `:position`):

      associations: [
        additional_contacts: {:ordered, :additional_contacts}
        # or {:ordered, :additional_contacts, :sort_order}
      ]

  For bare-atom and ordered mappings, Dobro shapes row attrs only — the schema
  changeset should `cast_assoc/2` (typically with `on_replace: :delete`) so
  inserts/updates/orphans sync by child primary key. Align the entity
  `identity:` field with that PK (or map it via field mappings).

  An ordered mapping takes options instead of a position field:

      associations: [
        provisions: {:ordered, :provisions, rest: {:in, :details}}
        # position: :sort_order, as above, is an option too
      ]

  `rest: {:in, container}` keeps every child field that is not a column of
  the child's schema in that map column: a polymorphic child (a oneof of
  entities) whose members hold different fields. It is written there, and
  read back beside the columns (write repo loads and read repo results), so
  a member loads from one flat map. A column wins over a stored key of the
  same name.
  """

  @type field_mapping ::
          atom()
          | {:in, atom()}
          | {:in, atom(), atom()}
          | {:spread, keyword()}

  @type association_mapping ::
          atom()
          | {atom(), atom()}
          | {:ordered, atom()}
          | {:ordered, atom(), atom()}
          | {:ordered, atom(), keyword()}

  @type t :: %{
          fields: %{optional(atom()) => field_mapping()},
          associations: %{optional(atom()) => association_mapping()}
        }

  @doc "Normalises keyword `mappings:` config into a map."
  @spec normalize(keyword() | t() | nil) :: t()
  def normalize(nil), do: empty()

  def normalize(mappings) when is_map(mappings) do
    %{
      fields: Map.new(Map.get(mappings, :fields, %{})),
      associations: Map.new(Map.get(mappings, :associations, %{}))
    }
  end

  def normalize(mappings) when is_list(mappings) do
    mappings = literal(mappings)

    %{
      fields: Map.new(Keyword.get(mappings, :fields, [])),
      associations: Map.new(Keyword.get(mappings, :associations, []))
    }
  end

  # Mappings written in a repo's `use` arrive quoted: a tuple of three or more
  # elements is `{:{}, meta, elements}` (`{:ordered, assoc, opts}`).
  defp literal({:{}, _meta, elements}) when is_list(elements),
    do: elements |> Enum.map(&literal/1) |> List.to_tuple()

  defp literal({left, right}), do: {literal(left), literal(right)}
  defp literal(list) when is_list(list), do: Enum.map(list, &literal/1)
  defp literal(other), do: other

  @doc """
  The associations whose children keep their own fields in a container
  (`rest:`). A read takes their rows whole: a selection cannot narrow them by
  column.
  """
  @spec rest_associations(t()) :: [atom()]
  def rest_associations(%{associations: associations}) do
    for {_field, {:ordered, assoc, opts}} <- associations,
        is_list(opts),
        Keyword.has_key?(opts, :rest),
        do: assoc
  end

  @doc "Empty mappings."
  @spec empty() :: t()
  def empty, do: %{fields: %{}, associations: %{}}

  @doc "Association names that must be preloaded for `to_domain`."
  @spec preload_names(t()) :: [atom()]
  def preload_names(%{associations: associations}) do
    associations
    |> Map.values()
    |> Enum.map(&assoc_name/1)
    |> Enum.uniq()
  end

  @doc """
  Returns true when `assoc` should be loaded for the given selection.

  An association is needed when it is selected directly, or when a domain field
  that maps from it (e.g. `role_ids` ← `:role_links`) is selected.
  """
  @spec association_selected?(atom(), Dobro.App.Selection.t() | nil, t()) :: boolean()
  def association_selected?(_assoc, nil, _mappings), do: true

  def association_selected?(assoc, %Dobro.App.Selection{} = selection, mappings) do
    Map.has_key?(selection.associations, assoc) or
      Enum.any?(mappings.associations, fn {domain_field, mapping} ->
        assoc_name(mapping) == assoc and field_selected?(selection, domain_field)
      end)
  end

  @doc """
  Projects id-list association mappings onto a read result.

  Bare-atom and ordered (full entity) mappings are skipped — the domain field
  already holds full values from write/query mapping.
  """
  @spec apply_to_result(term(), t()) :: term()
  def apply_to_result(result, %{associations: associations}) when map_size(associations) == 0,
    do: result

  def apply_to_result(result, %{associations: associations}) when is_map(result) do
    Enum.reduce(associations, result, fn
      {_domain_field, {:ordered, _assoc}}, acc ->
        acc

      # A child's `rest:` fields, read back beside its columns.
      {_domain_field, {:ordered, assoc, opts}}, acc when is_list(opts) ->
        case {Map.get(acc, assoc), Keyword.get(opts, :rest)} do
          {rows, {:in, container}} when is_list(rows) ->
            Map.put(acc, assoc, Enum.map(rows, &with_rest(&1, container)))

          _ ->
            acc
        end

      {_domain_field, {:ordered, _assoc, _position}}, acc ->
        acc

      # Only when the association was loaded; otherwise the field may come from
      # elsewhere (an `expr:`, say) or was not selected.
      {domain_field, {assoc, fk}}, acc when is_atom(assoc) and is_atom(fk) ->
        if Map.has_key?(acc, assoc),
          do: Map.put(acc, domain_field, ids_from_assoc(Map.get(acc, assoc), fk)),
          else: acc

      {_domain_field, assoc}, acc when is_atom(assoc) ->
        acc
    end)
  end

  def apply_to_result(result, _mappings), do: result

  @doc "Reads a domain field from a DTO using field mappings."
  @spec get_field(map(), atom(), field_mapping()) :: term()
  def get_field(dto, _domain_field, schema_field) when is_atom(schema_field) do
    Map.get(dto, schema_field)
  end

  def get_field(dto, domain_field, {:in, container}) do
    get_in_container(dto, container, domain_field)
  end

  def get_field(dto, _domain_field, {:in, container, key}) do
    get_in_container(dto, container, key)
  end

  def get_field(dto, _domain_field, {:spread, mapping}) when is_list(mapping) do
    result =
      Map.new(mapping, fn {domain_key, schema_col} ->
        {domain_key, Map.get(dto, schema_col)}
      end)

    if Enum.all?(result, fn {_k, v} -> is_nil(v) end), do: nil, else: result
  end

  @doc "Writes a domain field into a DTO using field mappings."
  @spec put_field(map(), atom(), term(), field_mapping()) :: map()
  def put_field(dto, _domain_field, value, schema_field) when is_atom(schema_field) do
    Map.put(dto, schema_field, value)
  end

  def put_field(dto, domain_field, value, {:in, container}) do
    put_in_container(dto, container, domain_field, value)
  end

  def put_field(dto, _domain_field, value, {:in, container, key}) do
    put_in_container(dto, container, key, value)
  end

  def put_field(dto, _domain_field, nil, {:spread, mapping}) when is_list(mapping) do
    Enum.reduce(mapping, dto, fn {_domain_key, schema_col}, acc ->
      Map.put(acc, schema_col, nil)
    end)
  end

  def put_field(dto, _domain_field, value, {:spread, mapping})
      when is_list(mapping) and is_map(value) do
    plain = dump_spread_value(value)

    Enum.reduce(mapping, dto, fn {domain_key, schema_col}, acc ->
      Map.put(acc, schema_col, Map.get(plain, domain_key))
    end)
  end

  @doc """
  The columns a lookup by domain `values` filters on, each field written
  through its mapping as a save writes it: a renamed field becomes its column,
  a `{:spread, …}` field (a value object's fields) its columns, and a field
  with no mapping keeps its name. A field kept `{:in, …}` a container has no
  column to look it up by, so it raises.
  """
  @spec to_columns(map(), %{optional(atom()) => field_mapping()}) :: map()
  def to_columns(values, field_mappings) do
    Enum.reduce(values, %{}, fn {field, value}, acc ->
      case Map.get(field_mappings, field) do
        nil ->
          Map.put(acc, field, value)

        mapping when elem(mapping, 0) == :in ->
          raise ArgumentError,
                "#{inspect(field)} is kept #{inspect(mapping)}, in a container, so a lookup " <>
                  "by it has no column: map an identity field to columns of its own"

        mapping ->
          put_field(acc, field, value, mapping)
      end
    end)
  end

  @doc """
  Reads a domain association field from the DTO.

  - `{assoc, fk}` — id-list extracted from association rows
  - `assoc` (bare atom) — full row maps for DomainValue / entity `load`
  - `{:ordered, assoc}` / `{:ordered, assoc, position}` — same as bare atom
  """
  @spec get_association(map(), association_mapping()) :: [term()]
  def get_association(dto, {:ordered, assoc}) when is_atom(assoc) do
    get_association(dto, assoc)
  end

  def get_association(dto, {:ordered, assoc, position})
      when is_atom(assoc) and is_atom(position) do
    get_association(dto, assoc)
  end

  def get_association(dto, {:ordered, assoc, opts}) when is_atom(assoc) and is_list(opts) do
    rows = get_association(dto, assoc)

    case Keyword.get(opts, :rest) do
      {:in, container} -> Enum.map(rows, &with_rest(&1, container))
      nil -> rows
    end
  end

  def get_association(dto, {assoc, fk}) when is_atom(assoc) and is_atom(fk) do
    ids_from_assoc(Map.get(dto, assoc), fk)
  end

  def get_association(dto, assoc) when is_atom(assoc) do
    rows_from_assoc(Map.get(dto, assoc))
  end

  @doc """
  Writes a domain association field as association attrs on the DTO.

  - `{assoc, fk}` — id-list becomes `[%{fk => id}, ...]`
  - `assoc` (bare atom) — entity/struct list becomes plain attr maps (via DTO)
  - `{:ordered, assoc}` / `{:ordered, assoc, position}` — same dump, plus
    stamps the position field from list index (default `:position`); nil values
    are dropped from each row so `cast_assoc` does not see `id: nil`
  - `{:ordered, assoc, opts}` — `position:` and `rest: {:in, container}`

  `schema` is the parent's Ecto schema: `rest:` finds the child's columns
  from it.
  """
  @spec put_association(map(), [term()], association_mapping(), module() | nil) :: map()
  def put_association(dto, values, mapping, schema \\ nil)

  def put_association(dto, values, {:ordered, assoc}, schema)
      when is_atom(assoc) and is_list(values) do
    put_association(dto, values, {:ordered, assoc, :position}, schema)
  end

  def put_association(dto, values, {:ordered, assoc, position_field}, schema)
      when is_atom(assoc) and is_atom(position_field) and is_list(values) do
    put_association(dto, values, {:ordered, assoc, [position: position_field]}, schema)
  end

  def put_association(dto, values, {:ordered, assoc, opts}, schema)
      when is_atom(assoc) and is_list(opts) and is_list(values) do
    position_field = Keyword.get(opts, :position, :position)
    split = rest_splitter(Keyword.get(opts, :rest), schema, assoc)

    rows =
      values
      |> Enum.with_index()
      |> Enum.map(fn {value, index} ->
        value
        |> dump_assoc_row()
        |> reject_nil_values()
        |> Map.put(position_field, index)
        |> split.()
      end)

    Map.put(dto, assoc, rows)
  end

  def put_association(dto, ids, {assoc, fk}, _schema)
      when is_atom(assoc) and is_atom(fk) and is_list(ids) do
    Map.put(dto, assoc, Enum.map(ids, fn id -> %{fk => id} end))
  end

  def put_association(dto, values, assoc, _schema) when is_atom(assoc) and is_list(values) do
    Map.put(dto, assoc, Enum.map(values, &dump_assoc_row/1))
  end

  @doc "Extracts foreign-key values from association rows."
  @spec ids_from_assoc(term(), atom()) :: [term()]
  def ids_from_assoc(%Ecto.Association.NotLoaded{}, _fk), do: []
  def ids_from_assoc(nil, _fk), do: []

  def ids_from_assoc(rows, fk) when is_list(rows) do
    Enum.map(rows, fn
      %{} = row -> Map.get(row, fk)
      other -> other
    end)
  end

  # `rest: {:in, container}`: a child's fields that are no column of its
  # schema go into the container.
  defp rest_splitter(nil, _schema, _assoc), do: & &1

  defp rest_splitter({:in, container}, schema, assoc) when is_atom(container) do
    columns = MapSet.new(child_columns(schema, assoc))

    fn row ->
      {kept, rest} = Map.split_with(row, fn {key, _} -> MapSet.member?(columns, key) end)
      Map.put(kept, container, rest)
    end
  end

  defp child_columns(schema, assoc) when is_atom(schema) and not is_nil(schema) do
    case schema.__schema__(:association, assoc) do
      %{related: related} ->
        related.__schema__(:fields)

      nil ->
        raise ArgumentError, "#{inspect(schema)} has no association #{inspect(assoc)}"
    end
  end

  defp child_columns(nil, assoc) do
    raise ArgumentError, "rest: on #{inspect(assoc)} needs the parent schema to find its columns"
  end

  # The container's keys beside the row's columns, which win.
  defp with_rest(row, container) do
    row = row_attrs(row)

    case Map.get(row, container) do
      rest when is_map(rest) ->
        rest
        |> Dobro.Schema.Input.normalize()
        |> Map.merge(Map.delete(row, container))

      _ ->
        Map.delete(row, container)
    end
  end

  defp assoc_name({:ordered, assoc}) when is_atom(assoc), do: assoc
  defp assoc_name({:ordered, assoc, _position}) when is_atom(assoc), do: assoc
  defp assoc_name({assoc, _fk}) when is_atom(assoc), do: assoc
  defp assoc_name(assoc) when is_atom(assoc), do: assoc

  defp rows_from_assoc(%Ecto.Association.NotLoaded{}), do: []
  defp rows_from_assoc(nil), do: []
  defp rows_from_assoc(rows) when is_list(rows), do: Enum.map(rows, &row_attrs/1)

  defp dump_assoc_row(%{__struct__: mod} = struct) do
    if function_exported?(mod, :value, 1) do
      mod.value(struct)
    else
      Dobro.App.DataTransfer.DTO.to_dto(struct)
    end
  end

  defp dump_assoc_row(%{} = map), do: map
  defp dump_assoc_row(other), do: other

  defp dump_spread_value(%{__struct__: mod} = struct) do
    if function_exported?(mod, :value, 1) do
      mod.value(struct)
    else
      struct
      |> Map.from_struct()
      |> Map.drop([:__meta__])
    end
  end

  defp dump_spread_value(%{} = map), do: map

  defp reject_nil_values(%{} = map) do
    Map.reject(map, fn {_k, v} -> is_nil(v) end)
  end

  defp reject_nil_values(other), do: other

  defp row_attrs(%{__struct__: _} = struct) do
    struct
    |> Map.from_struct()
    |> Map.drop([:__meta__])
  end

  defp row_attrs(%{} = map), do: Map.drop(map, [:__meta__])
  defp row_attrs(other), do: other

  defp get_in_container(dto, container, key) do
    case Map.get(dto, container) do
      nil -> nil
      %Ecto.Association.NotLoaded{} -> nil
      value -> container_get(value, key)
    end
  end

  defp put_in_container(dto, container, key, value) do
    current =
      case Map.get(dto, container) do
        nil -> %{}
        %Ecto.Association.NotLoaded{} -> %{}
        other -> container_to_map(other)
      end

    Map.put(dto, container, Map.put(current, key, value))
  end

  defp container_get(value, key) when is_map(value) do
    Map.get(value, key) || Map.get(value, Atom.to_string(key))
  end

  defp container_get(_value, _key), do: nil

  defp container_to_map(%{__struct__: _} = struct) do
    struct
    |> Map.from_struct()
    |> Map.drop([:__meta__, :id])
  end

  defp container_to_map(map) when is_map(map), do: map
  defp container_to_map(_), do: %{}

  defp field_selected?(%Dobro.App.Selection{fields: fields}, field) do
    MapSet.size(fields) == 0 or MapSet.member?(fields, field)
  end
end
