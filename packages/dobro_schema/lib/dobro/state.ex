defmodule Dobro.State do
  @moduledoc """
  Provides a pipeline for managing state
  """
  alias Dobro.Error

  alias Dobro.Schema.{
    FunctionRef,
    Input,
    ListOf,
    Modules,
    NonNull,
    OneOf,
    OneOfBy,
    OneOfInput,
    Types,
    Validations
  }

  import Dobro.Pipeline
  # @todo: move to domain layer
  alias Dobro.Schema.DomainValue

  @doc """
  Condition for `add_event(..., if: ...)`.

  Accepts a single field or a list of fields (true if **any** listed field
  differs between aggregate state and pipeline input):

      if: changed?(:name)
      if: changed?([:name, :email, :role_ids])

  With no argument, true if any field the input carries differs from state
  (fields the state does not have are ignored):

      if: changed?()
  """
  defmacro changed?(field_or_fields) do
    quote do
      {:changed, unquote(field_or_fields)}
    end
  end

  defmacro changed? do
    quote do
      {:changed, :input}
    end
  end

  @doc """
  The fields input may set: not `immutable:`, and not `computed:` (those are
  derived by `compute_all/1`).
  """
  def mutable_fields(%{} = pipeline) do
    pipeline.config.schema_module.__schema__()
    |> Enum.filter(fn {_field, {_type, opts}} ->
      not Keyword.get(opts, :immutable, false) and not Keyword.has_key?(opts, :computed)
    end)
    |> Enum.map(fn {field, _} -> field end)
  end

  @doc """
  Sets every `computed:` field from the cast values. Skipped once the pipeline
  has errors: a computed value would read fields that failed to cast.
  """
  def compute_all(%{} = pipeline) do
    bind(pipeline, fn pipeline ->
      schema_module = pipeline.config.schema_module

      schema_module.__schema__()
      |> Enum.filter(fn {_field, {_type, opts}} -> Keyword.has_key?(opts, :computed) end)
      # `@schema` accumulates in reverse; compute in declaration order.
      |> Enum.reverse()
      |> Enum.reduce(pipeline, fn {field, {_type, opts}}, pipeline ->
        value =
          FunctionRef.call(Keyword.fetch!(opts, :computed), schema_module, [pipeline.state.value],
            option: "computed:",
            field: field
          )

        put_in_value(pipeline, field, value)
      end)
    end)
  end

  def assign_all(%{} = pipeline) do
    mutable_fields(pipeline)
    |> Enum.reduce(pipeline, &assign(&2, &1))
  end

  def assign(%{} = pipeline, fields) when is_list(fields) do
    Enum.reduce(fields, pipeline, &assign(&2, &1))
  end

  def assign(%{} = pipeline, field, opts \\ []) when is_atom(field) do
    {type, schema_opts} = pipeline.config.schema_module.__schema__!(field)
    opts = Keyword.merge(schema_opts, opts)

    if Keyword.get(opts, :immutable, false) do
      add_error(pipeline, Error.new(:immutable, path: field))
    else
      assign_field(pipeline, field, type, opts)
    end
  end

  def assign_field(%{input: input} = pipeline, field, %ListOf{of_type: of_type}, opts) do
    if is_nil(Map.get(input, field)) and Keyword.has_key?(opts, :default) and
         not Keyword.get(opts, :required, false) do
      # An optional list with a declared `default:` takes it when the input
      # leaves the list out or sends nil: `default: nil` keeps "not set" apart
      # from an empty list (a settings override that empties its parent's).
      put_in(pipeline.state.value[field], Keyword.fetch!(opts, :default))
    else
      assign_list(pipeline, field, of_type, opts)
    end
  end

  def assign_field(%{input: input} = pipeline, field, type, opts)
      when (is_atom(type) or is_struct(type)) and is_list(opts) do
    value =
      input
      |> Map.get(field)
      |> maybe_trim(opts)
      |> then(&prepare(pipeline, &1, field, opts))
      |> then(&generate(pipeline, &1, field, opts))

    apply_field_value(pipeline, value, field, type, opts)
  end

  defp assign_list(%{input: input} = pipeline, field, of_type, opts) do
    # Missing and nil both mean "no list" for optional fields (VO structs often
    # carry nil for unset list_of attrs). Required empty lists still error below.
    value =
      case Map.get(input, field, []) do
        nil -> []
        other -> other
      end

    opts = Keyword.merge(opts, accumulate: true)

    # Initialise value to an empty list
    pipeline = put_in(pipeline.state.value[field], [])

    cond do
      not is_list(value) ->
        add_error(pipeline, Error.new(:must_be_list, path: field))

      Keyword.get(opts, :required, false) and value == [] ->
        add_error(
          pipeline,
          Error.new(:required, path: field, description: "#{field} is required")
        )

      true ->
        values = Enum.map(value, &prepare(pipeline, &1, field, opts))
        reduce_list_field(pipeline, values, field, of_type, opts)
    end
  end

  # `generate:` fills a field the input left blank (a create command's
  # identity: `generate: {Dobro.Domain.Id, :generate}`). A value the input
  # sends is kept and cast as usual.
  defp generate(pipeline, value, field, opts) when is_nil(value) or value == "" do
    case Keyword.get(opts, :generate) do
      nil ->
        value

      ref ->
        FunctionRef.call(ref, pipeline.config.schema_module, [],
          option: "generate:",
          field: field
        )
    end
  end

  defp generate(_pipeline, value, _field, _opts), do: value

  # `prepare:` shapes a child's input before it is cast (see `Dobro.Schema`).
  # The child is normalised first, so a struct (a value copied from another
  # record) is prepared again and a string key cannot outlast the one prepare
  # sets.
  defp prepare(pipeline, value, field, opts) do
    case {Keyword.get(opts, :prepare), value} do
      {nil, value} ->
        value

      {ref, %{} = child} ->
        FunctionRef.call(
          ref,
          pipeline.config.schema_module,
          [Input.normalize(child), pipeline.input],
          option: "prepare:",
          field: field
        )

      {_ref, value} ->
        value
    end
  end

  def validate(%{} = pipeline, specs) when is_list(specs) do
    Enum.reduce(specs, pipeline, &validate_field(&2, &1))
  end

  defp validate_field(pipeline, {field, {type, opts}}) do
    validate(pipeline, field, type, opts)
  end

  def validate(%{} = pipeline, field, %ListOf{of_type: of_type}, opts) do
    bind(pipeline, fn pipeline ->
      value =
        case Map.get(pipeline.state.value, field) do
          nil -> []
          other -> other
        end

      cond do
        not is_list(value) ->
          add_error(pipeline, Error.new(:must_be_list, path: field))

        Keyword.get(opts, :required, false) and value == [] ->
          add_error(
            pipeline,
            Error.new(:required, path: field, description: "#{field} is required")
          )

        true ->
          reduce_list_validation(pipeline, value, field, of_type, opts)
      end
    end)
  end

  def validate(%{} = pipeline, field, %NonNull{of_type: of_type}, opts) do
    validate(pipeline, field, of_type, opts)
  end

  def validate(%{} = pipeline, field, type, opts) do
    bind(pipeline, fn pipeline ->
      value = Map.get(pipeline.state.value, field)
      validate_field_value(pipeline, value, field, type, opts)
    end)
  end

  # Missing or empty
  def apply_field_value(%{} = pipeline, value, field, %NonNull{of_type: of_type}, opts) do
    cond do
      null_value?(value) ->
        merge_accumulated_errors(
          pipeline,
          field,
          opts,
          [Error.new(:required, path: field, description: "#{field} is required")]
        )

      # A oneof member is chosen as for a nullable one (`list_of(non_null(Node))`).
      one_of_type?(of_type) ->
        apply_field_value(pipeline, value, field, of_type, opts)

      true ->
        cast_field_value(pipeline, of_type, value, field, opts)
    end
  end

  def apply_field_value(%{} = pipeline, value, field, type, opts)
      when is_nil(value) or (is_binary(value) and value == "") or
             (is_list(value) and value == []) do
    if Keyword.get(opts, :required, false) and not memberless?(pipeline, type) do
      error = Error.new(:required, path: field, description: "#{field} is required")
      add_error(pipeline, error)
    else
      pipeline
    end
  end

  def apply_field_value(
        %{} = pipeline,
        value,
        field,
        %OneOf{of_types: of_types, discr_fn: discr_fn} = one_of,
        opts
      ) do
    apply_one_of(pipeline, value, field, one_of, of_types, discr_fn, opts)
  end

  def apply_field_value(%{} = pipeline, value, field, %OneOfBy{} = one_of_by, opts) do
    apply_one_of_by(pipeline, value, field, one_of_by, opts)
  end

  def apply_field_value(%{} = pipeline, value, field, %OneOfInput{} = one_of_input, opts) do
    # Legacy keyed schema type: store the unwrapped cast member.
    apply_keyed_one_of(pipeline, value, field, one_of_input.variants, opts)
  end

  def apply_field_value(%{} = pipeline, value, field, type, opts)
      when is_atom(type) and not is_nil(type) do
    cond do
      OneOf.one_of?(type) ->
        %OneOf{of_types: of_types, discr_fn: discr_fn} = one_of = type.__one_of__()
        apply_one_of(pipeline, value, field, one_of, of_types, discr_fn, opts)

      OneOfBy.one_of_by?(type) ->
        apply_one_of_by(pipeline, value, field, type.__one_of_by__(), opts)

      one_of_input_module?(type) ->
        apply_keyed_one_of(pipeline, value, field, type.__one_of_input__().variants, opts)

      true ->
        cast_field_value(pipeline, type, value, field, opts)
    end
  end

  def apply_field_value(%{} = pipeline, value, field, type, opts) do
    cast_field_value(pipeline, type, value, field, opts)
  end

  # A keyed exclusive envelope (e.g. GraphQL @oneOf) names its member by its
  # key, so the member's value need not say which it is; an unkeyed value (a
  # load, an event, a member struct) goes through discr_fn.
  defp apply_one_of(pipeline, value, field, _one_of, of_types, discr_fn, opts) do
    variants = OneOf.keyed_variants(of_types)

    case OneOfInput.unwrap(OneOfInput.new(variants), value) do
      {:ok, {name, variant_value}} ->
        cast_field_value(pipeline, Keyword.fetch!(variants, name), variant_value, field, opts)

      {:error, :one_of_exclusive} ->
        add_error(
          pipeline,
          Error.new(:one_of_exclusive,
            path: field,
            description: "#{field} allows exactly one variant"
          )
        )

      {:error, :one_of_required} ->
        cast_discriminated_member(pipeline, value, field, of_types, discr_fn, opts)
    end
  end

  # Sibling-field discr: unwrap keyed envelope for payload, resolve member via parent.
  defp apply_one_of_by(pipeline, value, field, %OneOfBy{} = one_of_by, opts) do
    variants = OneOfBy.keyed_variants(one_of_by)
    parent = parent_for_one_of_by(pipeline)

    case OneOfInput.unwrap(OneOfInput.new(variants), value) do
      {:ok, {name, variant_value}} ->
        keyed_type = Keyword.fetch!(variants, name)

        if controller_given?(one_of_by, parent) do
          cast_keyed_one_of_by_member(
            pipeline,
            keyed_type,
            variant_value,
            field,
            one_of_by,
            parent,
            opts
          )
        else
          # No sibling controller: the envelope's key names the member.
          cast_field_value(pipeline, keyed_type, variant_value, field, opts)
        end

      {:error, :one_of_exclusive} ->
        add_error(
          pipeline,
          Error.new(:one_of_exclusive,
            path: field,
            description: "#{field} allows exactly one variant"
          )
        )

      {:error, :one_of_required} ->
        cast_one_of_by_member(pipeline, value, field, one_of_by, parent, opts)
    end
  end

  defp controller_given?(%OneOfBy{controller_field: controller}, parent) do
    not is_nil(Map.get(parent, controller) || Map.get(parent, Atom.to_string(controller)))
  end

  # A keyed envelope with a sibling controller: the key must name the member the
  # controller resolves to.
  defp cast_keyed_one_of_by_member(pipeline, keyed_type, value, field, one_of_by, parent, opts) do
    case OneOfBy.resolve_member(one_of_by, parent) do
      {:ok, ^keyed_type} ->
        cast_field_value(pipeline, keyed_type, value, field, opts)

      {:ok, :none} ->
        add_error(
          pipeline,
          Error.new(:one_of_unexpected,
            path: field,
            description: "#{field} must be empty for this #{one_of_by.controller_field}"
          )
        )

      {:ok, _other} ->
        add_error(
          pipeline,
          Error.new(:one_of_mismatch,
            path: field,
            description: "#{field} does not match #{one_of_by.controller_field}"
          )
        )

      {:error, _} ->
        add_error(
          pipeline,
          Error.new(:could_not_assign,
            path: field,
            description: "#{field} could not resolve member from #{one_of_by.controller_field}"
          )
        )
    end
  end

  # A OneOfBy whose controller resolves to `:none` has no member, so null
  # satisfies `required: true`.
  defp memberless?(pipeline, type) do
    case one_of_by_for(type) do
      nil ->
        false

      one_of_by ->
        OneOfBy.resolve_member(one_of_by, parent_for_one_of_by(pipeline)) == {:ok, :none}
    end
  end

  defp one_of_by_for(%OneOfBy{} = one_of_by), do: one_of_by

  defp one_of_by_for(type) when is_atom(type) and not is_nil(type) do
    if OneOfBy.one_of_by?(type), do: type.__one_of_by__()
  end

  defp one_of_by_for(_type), do: nil

  # Prefer already-cast state values; keep input for not-yet-assigned (nil) siblings
  # so controller fields declared before this OneOfBy still resolve during assign_all.
  defp parent_for_one_of_by(pipeline) do
    input = pipeline.input || %{}
    state = pipeline.state.value || %{}

    Map.merge(input, Map.reject(state, fn {_key, value} -> is_nil(value) end))
  end

  defp cast_one_of_by_member(pipeline, value, field, one_of_by, parent, opts) do
    case OneOfBy.resolve_member(one_of_by, parent) do
      {:ok, :none} ->
        if OneOfBy.empty_value?(value) do
          put_in(pipeline.state.value, Map.put(pipeline.state.value, field, nil))
        else
          add_error(
            pipeline,
            Error.new(:one_of_unexpected,
              path: field,
              description: "#{field} must be empty for this #{one_of_by.controller_field}"
            )
          )
        end

      {:ok, of_type} ->
        cast_field_value(pipeline, of_type, value, field, opts)

      {:error, _} ->
        add_error(
          pipeline,
          Error.new(:could_not_assign,
            path: field,
            description: "#{field} could not resolve member from #{one_of_by.controller_field}"
          )
        )
    end
  end

  defp cast_discriminated_member(pipeline, value, field, of_types, discr_fn, opts) do
    of_type = discr_fn.(value)

    if Enum.member?(of_types, of_type) do
      cast_field_value(pipeline, of_type, value, field, opts)
    else
      apply_keyed_one_of(pipeline, value, field, OneOf.keyed_variants(of_types), opts)
    end
  end

  defp apply_keyed_one_of(pipeline, value, field, variants, opts) do
    case unwrap_or_resolve_member(variants, value) do
      {:ok, {_name, variant_type, variant_value}} ->
        case cast_one_of_variant(variant_type, variant_value) do
          {:ok, casted} ->
            put_in(pipeline.state.value, Map.put(pipeline.state.value, field, casted))

          {:error, errors} when is_list(errors) ->
            merge_accumulated_errors(pipeline, field, opts, errors)

          {:error, reason} ->
            add_error(
              pipeline,
              Error.new(reason, path: field, description: "invalid one_of variant")
            )
        end

      {:error, :one_of_required} ->
        if Keyword.get(opts, :required, false) do
          add_error(
            pipeline,
            Error.new(:required,
              path: field,
              description: "#{field} requires exactly one variant"
            )
          )
        else
          pipeline
        end

      {:error, :one_of_exclusive} ->
        add_error(
          pipeline,
          Error.new(:one_of_exclusive,
            path: field,
            description: "#{field} allows exactly one variant"
          )
        )

      {:error, :could_not_assign} ->
        add_error(pipeline, Error.new(:could_not_assign, path: field))
    end
  end

  defp unwrap_or_resolve_member(variants, value) do
    case OneOfInput.unwrap(OneOfInput.new(variants), value) do
      {:ok, {name, variant_value}} ->
        {:ok, {name, Keyword.fetch!(variants, name), variant_value}}

      {:error, :one_of_exclusive} = err ->
        err

      {:error, :one_of_required} ->
        resolve_untagged_member(variants, value)
    end
  end

  # A member's struct, or its twin's: a struct of another oneof whose member
  # has the same leaf name (an input contract cast into its domain oneof), so
  # the same key.
  defp resolve_untagged_member(variants, %{__struct__: mod} = value) do
    key = OneOf.member_key(mod)

    case Enum.find(variants, fn {name, type} -> type == mod or name == key end) do
      {name, type} -> {:ok, {name, type, value}}
      nil -> {:error, :could_not_assign}
    end
  end

  defp resolve_untagged_member(variants, value) when is_map(value) do
    variants
    |> Enum.find_value(fn {name, type} ->
      case cast_one_of_variant(type, value) do
        {:ok, casted} -> {:ok, {name, type, casted}}
        _ -> nil
      end
    end)
    |> case do
      {:ok, _} = ok -> ok
      nil -> {:error, :one_of_required}
    end
  end

  defp resolve_untagged_member(_variants, _), do: {:error, :one_of_required}

  defp one_of_type?(%OneOf{}), do: true
  defp one_of_type?(%OneOfBy{}), do: true
  defp one_of_type?(%OneOfInput{}), do: true

  defp one_of_type?(type) when is_atom(type) and not is_nil(type) do
    OneOf.one_of?(type) or OneOfBy.one_of_by?(type) or one_of_input_module?(type)
  end

  defp one_of_type?(_type), do: false

  defp one_of_input_module?(module) when is_atom(module) do
    Modules.elixir?(module) and Code.ensure_loaded?(module) and
      function_exported?(module, :__one_of_input__, 0)
  end

  defp cast_one_of_variant(type, value) when is_atom(type) do
    cond do
      Types.type_exists?(type) ->
        {:ok, Types.type_module(type).new(value)}

      # Loaded first: `function_exported?/3` is false for a module not loaded
      # yet (dev and test load lazily), which would keep the value uncast.
      Code.ensure_loaded?(type) and function_exported?(type, :new, 1) ->
        type.new(value)

      true ->
        {:ok, value}
    end
  end

  defp cast_one_of_variant(_type, value), do: {:ok, value}

  def cast_field_value(%{} = pipeline, type, value, field, opts) do
    if Types.type_exists?(type) do
      case cast_primitive(Types.type_module(type), value) do
        {:ok, value} ->
          apply_primitive(pipeline, value, field, type, opts)

        :error ->
          merge_accumulated_errors(pipeline, field, opts, [
            Error.new(:invalid, path: field, description: "#{field} is invalid")
          ])
      end
    else
      apply_value_object(pipeline, value, field, type, opts)
    end
  end

  # A strict type (`Dobro.Schema.Type.cast/1`) refuses a value it cannot read;
  # the others coerce it with `new/1`, as they always have.
  defp cast_primitive(type_module, value) do
    # Loaded first: `function_exported?/3` is false for a module not loaded
    # yet (dev and test load lazily).
    if Code.ensure_loaded?(type_module) and function_exported?(type_module, :cast, 1),
      do: type_module.cast(value),
      else: {:ok, type_module.new(value)}
  end

  defp validate_field_value(%{} = pipeline, value, field, type, opts)
       when is_nil(value) or (is_binary(value) and value == "") or
              (is_list(value) and value == []) do
    if Keyword.get(opts, :required, false) and not memberless?(pipeline, type) do
      error = Error.new(:required, path: field, description: "#{field} is required")
      add_error(pipeline, error)
    else
      pipeline
    end
  end

  defp validate_field_value(%{} = pipeline, value, field, type, opts) do
    validators = Keyword.get(opts, :validate, [])

    case Validations.validate_attr(value, field, type, validators) do
      :ok ->
        pipeline

      {:error, errors} ->
        merge_errors(pipeline, errors)
    end
  end

  defp apply_primitive(%{} = pipeline, value, field, type, opts) do
    validators = Keyword.get(opts, :validate, [])
    accumulate = Keyword.get(opts, :accumulate, false)

    case Validations.validate_attr(value, field, type, validators) do
      :ok ->
        value =
          if accumulate do
            items = pipeline.state.value[field] || []
            Map.put(pipeline.state.value, field, items ++ [value])
          else
            Map.put(pipeline.state.value, field, value)
          end

        put_in(pipeline.state.value, value)

      {:error, errors} ->
        merge_accumulated_errors(pipeline, field, opts, errors)
    end
  end

  defp apply_value_object(%{} = pipeline, value, field, type, opts) do
    accumulate = Keyword.get(opts, :accumulate, false)

    case type.new(value) do
      {:ok, vo_state} ->
        put_value_object_state(pipeline, field, vo_state, accumulate)

      {:error, errors} ->
        merge_value_object_errors(pipeline, field, type, errors, accumulate)
    end
  end

  @doc """
  Gates the pipeline with a pure check over current `state` and `input`.

  `fun` must be arity 2 and return:

    * `:ok` — continue
    * `{:error, error}` — add `error` (or a list of errors) and short-circuit

  Unlike `Dobro.Pipeline.step/2`, preconditions cannot rewrite the pipeline —
  use `step` when the callback must mutate input/state.
  """
  def precondition(%{} = pipeline, fun) when is_function(fun, 2) do
    bind(pipeline, fn pipeline ->
      case fun.(pipeline.state, pipeline.input) do
        :ok -> pipeline
        {:error, error} -> add_error(pipeline, error)
      end
    end)
  end

  def put_in_value(%{} = pipeline, field, value) do
    put_in(pipeline.state.value, Map.put(pipeline.state.value, field, value))
  end

  # @todo: check intersection

  @doc """
  Hydrates the pipeline with the given fields
  Like assign, but runs no validations, preconditions including for Value Objects
  To be used when deserialising from events
  """
  def hydrate(%{} = pipeline, fields) when is_list(fields) do
    bind(pipeline, fn pipeline ->
      schema_module = pipeline.config.schema_module

      fields
      |> Enum.reduce(pipeline, &hydrate_field(&2, schema_module, &1))
    end)
  end

  @doc """
  Hydrates the pipeline with all fields
  Like hydrate, but runs no validations, preconditions including for Value Objects
  To be used when deserialising from events
  """
  def hydrate_all(%{} = pipeline) do
    schema_module = pipeline.config.schema_module

    fields = schema_module.__schema__() |> Enum.map(fn {field, _} -> field end)
    hydrate(pipeline, fields)
  end

  defp reduce_list_field(pipeline, values, field, of_type, opts) do
    Enum.reduce(values, pipeline, fn value, pipeline ->
      apply_field_value(pipeline, maybe_trim(value, opts), field, of_type, opts)
    end)
  end

  defp reduce_list_validation(pipeline, values, field, of_type, opts) do
    Enum.reduce(values, pipeline, fn item, pipeline ->
      validate_field_value(pipeline, item, field, of_type, opts)
    end)
  end

  defp put_value_object_state(pipeline, field, vo_state, accumulate) do
    value =
      if accumulate do
        items = pipeline.state.value[field] || []
        Map.put(pipeline.state.value, field, items ++ [vo_state])
      else
        Map.put(pipeline.state.value, field, vo_state)
      end

    put_in(pipeline.state.value, value)
  end

  defp merge_value_object_errors(pipeline, field, type, errors, accumulate) do
    index = if accumulate, do: length(pipeline.state.value[field] || []), else: nil
    path_prefix = if index, do: "#{field}[#{index}]", else: to_string(field)

    if singular_value_object?(type) do
      merge_errors(pipeline, Enum.map(errors, &%{&1 | path: field}))
    else
      pipeline
      |> add_error(Error.new(:invalid, path: field, description: "#{field} is invalid"))
      |> merge_errors(errors, path_prefix: path_prefix)
    end
  end

  defp singular_value_object?(type) do
    Modules.elixir?(type) and Code.ensure_loaded?(type) and
      function_exported?(type, :singular?, 0) and type.singular?()
  end

  defp null_value?(nil), do: true
  defp null_value?(""), do: true
  defp null_value?(_), do: false

  # Opt-in via `field :name, :string, trim: true`. Runs on assign only (not hydrate),
  # so blank-after-trim (`"   "` → `""`) uses the existing empty-string → absent path.
  defp maybe_trim(value, opts) when is_binary(value) do
    if Keyword.get(opts, :trim, false), do: String.trim(value), else: value
  end

  defp maybe_trim(value, _opts), do: value

  defp merge_accumulated_errors(pipeline, field, opts, errors) do
    if Keyword.get(opts, :accumulate, false) do
      index = length(pipeline.state.value[field] || [])
      path_prefix = "#{field}[#{index}]"

      errors =
        Enum.map(errors, fn
          %{path: ^field} = error ->
            %{error | path: path_prefix}

          error ->
            %{error | path: Enum.join([path_prefix, error.path] |> Enum.filter(& &1), ".")}
        end)

      merge_errors(pipeline, errors)
    else
      merge_errors(pipeline, errors)
    end
  end

  defp hydrate_field(pipeline, schema_module, field) do
    if Map.has_key?(pipeline.input, field) do
      {type, _} = schema_module.__schema__!(field)
      hydrate_input_field(pipeline, field, type)
    else
      pipeline
    end
  end

  defp hydrate_input_field(pipeline, field, type) do
    parent = parent_for_one_of_by(pipeline)

    case DomainValue.load(Map.get(pipeline.input, field), type, parent) do
      {:ok, value} ->
        put_in(pipeline.state.value, Map.put(pipeline.state.value, field, value))

      {:error, errors} when is_list(errors) ->
        merge_errors(pipeline, errors, path_prefix: field)

      {:error, error} ->
        add_error(pipeline, error, path_prefix: field)
    end
  end
end
