defmodule Dobro.Schema.OneOf do
  @moduledoc """
  A value that is exactly one of several schema types.

  ## Inline

      field :node, one_of([Leaf, Group], &MyApp.discr/1)

  ## Named (reusable type for contracts / GraphQL naming)

      defoneof DependencyNode, types: [Dependency, DependencyGroup] do
        def discr(%{operator: _}), do: DependencyGroup
        def discr(%{"operator" => _}), do: DependencyGroup
        def discr(_), do: Dependency
      end

      field :dependencies, list_of(DependencyNode)

  Or with `use` (equivalent):

      defmodule DependencyNode do
        use Dobro.Schema.OneOf,
          types: [Dependency, DependencyGroup],
          discr: &__MODULE__.discr/1

        def discr(%{operator: _}), do: DependencyGroup
        def discr(_), do: Dependency
      end

  The module body must define `discr/1`. Transports may encode a one_of as an
  exclusive-key map (e.g. GraphQL `@oneOf`). Keys are the underscored leaf module
  name (`DependencyGroup` → `:dependency_group`). That encoding is mechanical —
  not part of the Dobro type meaning. A keyed value is cast as the member its
  key names; `discr/1` decides for an unkeyed one (a load, an event), and a
  struct of a twin oneof's member (an input contract with the same leaf name)
  is cast as the member with its key.

  ## Shared fields

  Fields every member declares, with the same type, can be named as shared:

      defoneof Provision, types: [CoffinProvision, FlowersProvision],
        shared: [:id, :provision_type, :notes] do
        def discr(%{provision_type: :coffin}), do: CoffinProvision
        ...
      end

  Each member is checked at compile time (a member without one, or with
  another type or `required:`, is refused). GraphQL projects a result oneof with shared
  fields as an interface its members implement, instead of a union; inputs
  stay a keyed `@oneOf`.
  """

  defstruct [:of_types, :discr_fn]

  @type t :: %__MODULE__{of_types: [module()], discr_fn: (term() -> module())}

  def new(of_types, discr_fn)
      when is_list(of_types) and of_types != [] and is_function(discr_fn, 1) do
    struct(__MODULE__, %{of_types: of_types, discr_fn: discr_fn})
  end

  @doc """
  When used without options, imports `defoneof/3`.

  When used with `:types` and `:discr`, configures the current module as a OneOf.
  """
  defmacro __using__(opts) do
    if opts == [] do
      quote do
        import Dobro.Schema.OneOf, only: [defoneof: 3]
      end
    else
      types = Keyword.fetch!(opts, :types)
      discr = Keyword.fetch!(opts, :discr)
      shared = Keyword.get(opts, :shared, [])

      unless is_list(types) and types != [] do
        raise ArgumentError, "Dobro.Schema.OneOf requires a non-empty :types list"
      end

      unless is_list(shared) and Enum.all?(shared, &is_atom/1) do
        raise ArgumentError, "Dobro.Schema.OneOf :shared must be a list of field names"
      end

      quote do
        @dobro_one_of_types unquote(types)
        @dobro_one_of_discr unquote(discr)
        @dobro_one_of_shared unquote(shared)

        Dobro.Schema.OneOf.check_shared!(__MODULE__, @dobro_one_of_types, @dobro_one_of_shared)

        @doc false
        def __one_of_types__, do: @dobro_one_of_types

        @doc false
        def __one_of_shared__, do: @dobro_one_of_shared

        @doc false
        def __one_of__ do
          Dobro.Schema.OneOf.new(@dobro_one_of_types, @dobro_one_of_discr)
        end

        @doc false
        def __schema__, do: []

        @doc "Returns the member module for `value`, or `nil` when it does not match."
        def resolve_type(value) do
          type = @dobro_one_of_discr.(value)
          if type in @dobro_one_of_types, do: type, else: nil
        end
      end
    end
  end

  @doc """
  Defines a named OneOf module.

  The `do` block must define `discr/1`. Additional functions (`cast/1`, `dump/1`,
  etc.) may be declared in the same block.
  """
  defmacro defoneof(module_name, opts, do: block) do
    types = Keyword.fetch!(opts, :types)
    shared = Keyword.get(opts, :shared, [])

    unless is_list(types) and types != [] do
      raise ArgumentError, "defoneof requires a non-empty :types list"
    end

    quote do
      defmodule unquote(module_name) do
        use Dobro.Schema.OneOf,
          types: unquote(types),
          discr: &__MODULE__.discr/1,
          shared: unquote(shared)

        unquote(block)
      end
    end
  end

  @doc """
  Refuses shared fields that a member does not declare, or declares with
  another type than the others. Run when the oneof compiles.
  """
  def check_shared!(_one_of, _types, []), do: :ok

  def check_shared!(one_of, types, shared) do
    for field <- shared do
      declared =
        Enum.map(types, fn type ->
          Code.ensure_compiled!(type)

          case List.keyfind(type.__schema__(), field, 0) do
            # Required too: a transport types the shared field once (GraphQL
            # an interface's field, which each member must match).
            {^field, {field_type, opts}} ->
              {field_type, Keyword.get(opts, :required, false)}

            nil ->
              raise ArgumentError,
                    "#{inspect(one_of)} shares #{inspect(field)}, " <>
                      "which its member #{inspect(type)} does not declare"
          end
        end)

      case Enum.uniq(declared) do
        [_type] ->
          :ok

        _types ->
          raise ArgumentError,
                "#{inspect(one_of)} shares #{inspect(field)}, " <>
                  "which its members declare with different types"
      end
    end

    :ok
  end

  @doc """
  The shared fields' schema (`[{field, {type, opts}}]`), as its first member
  declares them; `[]` for a oneof without shared fields.
  """
  def shared_schema(one_of) when is_atom(one_of) do
    case one_of.__one_of_shared__() do
      [] ->
        []

      shared ->
        schema = one_of.__one_of_types__() |> hd() |> then(& &1.__schema__())
        Enum.map(shared, &List.keyfind(schema, &1, 0))
    end
  end

  @doc "True when `module` was defined with `use Dobro.Schema.OneOf` or `defoneof`."
  def one_of?(module) when is_atom(module) do
    match?({:module, _}, Code.ensure_compiled(module)) and
      function_exported?(module, :__one_of_types__, 0)
  end

  def one_of?(_), do: false

  @doc """
  Mechanical key for exclusive-key encodings of a member module.

  Underscored leaf name only: `Foo.Bar.DependencyGroup` → `:dependency_group`.
  """
  def member_key(module) when is_atom(module) do
    module
    |> Module.split()
    |> List.last()
    |> Macro.underscore()
    |> String.to_atom()
  end

  @doc "Keyword list of `member_key => member_module` for exclusive-key encodings."
  def keyed_variants(%__MODULE__{of_types: types}), do: keyed_variants(types)

  def keyed_variants(module) when is_atom(module) do
    keyed_variants(module.__one_of_types__())
  end

  def keyed_variants(types) when is_list(types) do
    Enum.map(types, fn type -> {member_key(type), type} end)
  end
end
