defmodule Dobro.Schema.OneOfBy do
  @moduledoc """
  A value that is exactly one of several schema types, chosen by a sibling field.

  Unlike `Dobro.Schema.OneOf` (value self-describes via `discr/1`), `OneOfBy`
  resolves the member from a controller field on the parent map:

      defoneof_by ActionParams,
        types: [
          create_resource: CreateResourceParams,
          send_notification: SendNotificationParams
        ],
        by: :action

      field :action, ActionKind, required: true
      field :params, ActionParams

  Each member is named by its controller value, and `resolve/1` is generated:
  it takes the value as an atom or its name. `others: :none` resolves a value
  not listed to `:none` (a known value with no member) instead of nil.

  With a plain list of members, the block defines `resolve/1` itself:

      defoneof_by ActionParams,
        types: [CreateResourceParams, SendNotificationParams],
        by: :action do
        def resolve(:create_resource), do: CreateResourceParams
        def resolve(:send_notification), do: SendNotificationParams
      end

  Transports may still encode the
  payload as an exclusive-key map (e.g. GraphQL `@oneOf`); that encoding is
  mechanical — membership is decided by the controller field.

  `resolve/1` returns one of:

    * a member module — the value is cast as that member;
    * `:none` — a known controller value with no member: the value must be
      null (an empty map counts as null), and a `required: true` field is
      satisfied by null;
    * `nil` — an unknown controller value, which is an error.
  """

  alias Dobro.Schema.OneOf

  defstruct [:of_types, :controller_field, :resolve_fn]

  @type t :: %__MODULE__{
          of_types: [module()],
          controller_field: atom(),
          resolve_fn: (term() -> module() | :none | nil)
        }

  def new(of_types, controller_field, resolve_fn)
      when is_list(of_types) and of_types != [] and is_atom(controller_field) and
             is_function(resolve_fn, 1) do
    struct(__MODULE__, %{
      of_types: of_types,
      controller_field: controller_field,
      resolve_fn: resolve_fn
    })
  end

  @doc """
  When used without options, imports `defoneof_by/2` and `defoneof_by/3`.

  When used with `:types` and `:by`, configures the current module as a
  OneOfBy. With keyword types (`[create_resource: CreateResourceParams]`),
  `resolve/1` is generated: the member for a controller value (an atom or its
  name), `others:` for a value not listed (nil, or `:none` for values without
  a member). With a plain list, `:resolve` names it.
  """
  defmacro __using__(opts) do
    if opts == [] do
      quote do
        import Dobro.Schema.OneOfBy, only: [defoneof_by: 2, defoneof_by: 3]
      end
    else
      types = Keyword.fetch!(opts, :types)
      by = Keyword.fetch!(opts, :by)
      resolve = Keyword.get(opts, :resolve)
      others = Keyword.get(opts, :others)

      unless is_atom(by) do
        raise ArgumentError, "Dobro.Schema.OneOfBy requires :by to be an atom field name"
      end

      unless others in [nil, :none] do
        raise ArgumentError, "Dobro.Schema.OneOfBy :others is nil or :none"
      end

      quote do
        @dobro_one_of_by_tags Dobro.Schema.OneOf.__tags__(unquote(types), nil)
        @dobro_one_of_by_types Dobro.Schema.OneOf.__types__(unquote(types))
        @dobro_one_of_by_controller unquote(by)
        @dobro_one_of_by_resolve Dobro.Schema.OneOfBy.__resolve__(
                                   @dobro_one_of_by_tags,
                                   unquote(resolve),
                                   &__MODULE__.resolve/1
                                 )

        @doc false
        def __one_of_by_types__, do: @dobro_one_of_by_types

        @doc false
        def __one_of_by_tags__, do: @dobro_one_of_by_tags

        @doc false
        def __one_of_by_controller__, do: @dobro_one_of_by_controller

        @doc false
        def __one_of_by__ do
          Dobro.Schema.OneOfBy.new(
            @dobro_one_of_by_types,
            @dobro_one_of_by_controller,
            @dobro_one_of_by_resolve
          )
        end

        @doc false
        def __schema__, do: []

        @doc """
        Returns the member module for a controller value, or from a member struct
        (e.g. GraphQL union `resolve_type`). Returns `nil` when unknown or when
        the controller value has no member (`:none`).
        """
        def resolve_type(%mod{}) when mod in @dobro_one_of_by_types, do: mod

        def resolve_type(controller_value) do
          type = @dobro_one_of_by_resolve.(controller_value)
          if type in @dobro_one_of_by_types, do: type, else: nil
        end

        if @dobro_one_of_by_tags != [] do
          @doc """
          The member for a controller value (an atom or its name), `#{inspect(unquote(others))}`
          for one not listed, or nil for none.
          """
          def resolve(nil), do: nil

          def resolve(value) do
            Dobro.Schema.OneOf.member_for_tag(@dobro_one_of_by_tags, value) || unquote(others)
          end
        end
      end
    end
  end

  @doc false
  # Keyword types generate `resolve/1`; a plain list names it.
  def __resolve__([], nil, _generated) do
    raise ArgumentError,
          "Dobro.Schema.OneOfBy names its members by controller value " <>
            "(types: [value: Member, …]) or takes :resolve"
  end

  def __resolve__([], resolve, _generated), do: resolve
  def __resolve__(_tags, nil, generated), do: generated

  def __resolve__(_tags, _resolve, _generated) do
    raise ArgumentError,
          "Dobro.Schema.OneOfBy with keyword types generates resolve/1; drop :resolve"
  end

  @doc """
  Defines a named OneOfBy module.

  With keyword types, `resolve/1` is generated and the block is optional;
  otherwise the block must define `resolve/1`. Additional functions (`cast/1`,
  `dump/1`, etc.) may be declared in the same block.
  """
  defmacro defoneof_by(module_name, opts) do
    build_defoneof_by(module_name, opts, nil)
  end

  defmacro defoneof_by(module_name, opts, do: block) do
    build_defoneof_by(module_name, opts, block)
  end

  defp build_defoneof_by(module_name, opts, block) do
    types = Keyword.fetch!(opts, :types)
    by = Keyword.fetch!(opts, :by)

    unless is_list(types) and types != [] do
      raise ArgumentError, "defoneof_by requires a non-empty :types list"
    end

    unless is_atom(by) do
      raise ArgumentError, "defoneof_by requires :by to be an atom field name"
    end

    keyword? = Enum.all?(types, &match?({tag, _} when is_atom(tag), &1))

    use_opts =
      if keyword?, do: opts, else: Keyword.put(opts, :resolve, quote(do: &__MODULE__.resolve/1))

    quote do
      defmodule unquote(module_name) do
        use Dobro.Schema.OneOfBy, unquote(use_opts)

        unquote(block)
      end
    end
  end

  @doc "True when `module` was defined with `use Dobro.Schema.OneOfBy` or `defoneof_by`."
  def one_of_by?(module) when is_atom(module) do
    Dobro.Schema.Modules.elixir?(module) and match?({:module, _}, Code.ensure_compiled(module)) and
      function_exported?(module, :__one_of_by_types__, 0)
  end

  def one_of_by?(_), do: false

  @doc "Keyword list of `member_key => member_module` for exclusive-key encodings."
  def keyed_variants(%__MODULE__{of_types: types}), do: OneOf.keyed_variants(types)

  def keyed_variants(module) when is_atom(module) do
    OneOf.keyed_variants(module.__one_of_by_types__())
  end

  def keyed_variants(types) when is_list(types), do: OneOf.keyed_variants(types)

  @doc """
  Resolves the member module from a parent map using the controller field.

  Returns `{:ok, :none}` when the controller value is known but has no member.
  """
  def resolve_member(%__MODULE__{} = one_of_by, parent) when is_map(parent) do
    controller =
      Map.get(parent, one_of_by.controller_field) ||
        Map.get(parent, Atom.to_string(one_of_by.controller_field))

    case one_of_by.resolve_fn.(controller) do
      :none ->
        {:ok, :none}

      type ->
        if Enum.member?(one_of_by.of_types, type) do
          {:ok, type}
        else
          {:error, :could_not_resolve}
        end
    end
  end

  def resolve_member(module, parent) when is_atom(module) and is_map(parent) do
    resolve_member(module.__one_of_by__(), parent)
  end

  @doc "True when a value carries nothing for a member-less (`:none`) controller value."
  def empty_value?(nil), do: true
  def empty_value?(value) when is_map(value) and map_size(value) == 0, do: true
  def empty_value?(_value), do: false
end
