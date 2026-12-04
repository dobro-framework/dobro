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

  `discr/1` says which member an unkeyed value is (a load, an event). Without
  one (and without `tag:`), only a keyed value casts: transports may encode a
  one_of as an exclusive-key map (e.g. GraphQL `@oneOf`), keyed by the
  underscored leaf module name (`DependencyGroup` → `:dependency_group`). That
  encoding is mechanical — not part of the Dobro type meaning. A keyed value
  is cast as the member its key names, and a struct of a twin oneof's member
  (an input contract with the same leaf name) as the member with its key.

  ## Tagged members

  When a field of each member says which it is, name the members by that
  field's value and the field as `tag:`:

      defoneof Provision,
        tag: :provision_type,
        types: [coffin: CoffinProvision, flowers: FlowersProvision] do
        shared do
          field :id, :uuid
          field :provision_type, ProvisionType, immutable: true
        end
      end

  `discr/1` is then generated (it reads the tag, an atom or its name, from an
  atom or string key), as is `resolve/1`, the member for a tag. The tag field
  must be shared; each member that implements the oneof gets its tag as the
  field's `default:`.

  ## Shared fields

  Fields every member has are declared once, in `shared`, and each member
  receives them by implementing the oneof:

      defoneof Provision, types: [CoffinProvision, FlowersProvision] do
        shared do
          field :id, :uuid
          field :notes, :string, trim: true
        end

        def discr(...)
      end

      defcontract CoffinProvision, implements: Provision do
        field :size, :integer
      end

  A member may not declare a shared field again, and every member of a oneof
  with shared fields must implement it (checked once the project compiles).
  GraphQL projects a result oneof with shared fields as an interface its
  members implement, instead of a union; inputs stay a keyed `@oneOf`.

  A member reads the oneof while it compiles, so declare the oneof before its
  members. In a module that holds both (a contracts module), a member named by
  its last name alone in `types:` is taken to be a sibling: `CoffinProvision`
  in `MyApp.Contracts` is `MyApp.Contracts.CoffinProvision`. Code in the
  oneof's block (a hand-written `discr/1`) runs before those members exist,
  so it aliases them by their full names.
  """

  defstruct [:of_types, :discr_fn]

  @type t :: %__MODULE__{of_types: [module()], discr_fn: (term() -> module())}

  @pending_attr :__dobro_one_of_pending__

  def new(of_types, discr_fn)
      when is_list(of_types) and of_types != [] and is_function(discr_fn, 1) do
    struct(__MODULE__, %{of_types: of_types, discr_fn: discr_fn})
  end

  @doc """
  When used without options, imports `defoneof/2` and `defoneof/3`.

  When used with `:types`, configures the current module as a OneOf: `:tag`
  or `:discr` say which member an unkeyed value is (neither: only keyed
  values cast), and `shared do … end` declares the fields its members share.
  """
  defmacro __using__(opts) do
    if opts == [] do
      quote do
        import Dobro.Schema.OneOf, only: [defoneof: 2, defoneof: 3]
      end
    else
      types = Keyword.fetch!(opts, :types)
      tag = Keyword.get(opts, :tag)
      discr = Keyword.get(opts, :discr)

      if Keyword.has_key?(opts, :shared) do
        raise ArgumentError,
              "Dobro.Schema.OneOf :shared is a block: declare the fields in `shared do … end`"
      end

      if tag && discr do
        raise ArgumentError, "Dobro.Schema.OneOf takes :tag or :discr, not both"
      end

      unless is_nil(tag) or is_atom(tag) do
        raise ArgumentError, "Dobro.Schema.OneOf :tag must be a field name"
      end

      discr =
        cond do
          tag -> quote(do: &__MODULE__.discr/1)
          discr -> discr
          true -> quote(do: &Dobro.Schema.OneOf.no_member/1)
        end

      quote do
        @dobro_one_of_tags Dobro.Schema.OneOf.__tags__(unquote(types), unquote(tag))
        @dobro_one_of_types Dobro.Schema.OneOf.__types__(unquote(types))
        @dobro_one_of_tag unquote(tag)
        @dobro_one_of_discr unquote(discr)

        Module.register_attribute(__MODULE__, :dobro_one_of_shared, accumulate: true)
        import Dobro.Schema.OneOf, only: [shared: 1]

        @before_compile Dobro.Schema.OneOf
        @after_verify Dobro.Schema.OneOf

        @doc false
        def __one_of_types__, do: @dobro_one_of_types

        @doc false
        def __one_of_tags__, do: @dobro_one_of_tags

        @doc false
        def __one_of_tag__, do: @dobro_one_of_tag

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

        if @dobro_one_of_tags != [] do
          @doc "The member for a tag (an atom or its name), or nil."
          def resolve(tag), do: Dobro.Schema.OneOf.member_for_tag(@dobro_one_of_tags, tag)
        end

        if @dobro_one_of_tag do
          @doc "The member a value's tag names, or nil."
          def discr(%{} = value) do
            tag = @dobro_one_of_tag
            resolve(Map.get(value, tag) || Map.get(value, Atom.to_string(tag)))
          end

          def discr(_value), do: nil
        end
      end
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    shared = env.module |> Module.get_attribute(:dobro_one_of_shared) |> Enum.reverse()
    tag = Module.get_attribute(env.module, :dobro_one_of_tag)

    if tag && not List.keymember?(shared, tag, 0) do
      raise ArgumentError,
            "#{inspect(env.module)} is tagged by #{inspect(tag)}, which is not one of its shared fields"
    end

    quote do
      @doc false
      def __one_of_shared__, do: unquote(Macro.escape(shared))
    end
  end

  @doc false
  def __after_verify__(module), do: check_members!(module)

  @doc """
  Declares the fields every member shares, with their types and options.
  Members receive them by implementing the oneof (`implements:`).
  """
  defmacro shared(do: block) do
    fields =
      block
      |> block_expressions()
      |> Enum.map(fn
        {:field, _meta, [name, type]} ->
          quote do
            Dobro.Schema.OneOf.__shared_field__(__MODULE__, unquote(name), unquote(type), [])
          end

        {:field, _meta, [name, type, opts]} ->
          quote do
            Dobro.Schema.OneOf.__shared_field__(
              __MODULE__,
              unquote(name),
              unquote(type),
              unquote(opts)
            )
          end

        other ->
          raise ArgumentError,
                "shared takes only `field` declarations, got: #{Macro.to_string(other)}"
      end)

    quote do
      import Dobro.Schema.TypeHelpers, only: [list_of: 1, non_null: 1]
      unquote_splicing(fields)
    end
  end

  @doc false
  def __shared_field__(module, name, type, opts) when is_atom(name) and is_list(opts) do
    Module.put_attribute(module, :dobro_one_of_shared, {name, {type, opts}})
  end

  @doc false
  # The tags of keyword types (`[coffin: Coffin]`), or `[]` for a plain list.
  def __tags__(types, tag) do
    check_types!(types)

    cond do
      tagged?(types) ->
        types

      tag ->
        raise ArgumentError,
              "a oneof tagged by #{inspect(tag)} names its members by tag: " <>
                "types: [tag: Member, …]"

      true ->
        []
    end
  end

  @doc false
  def __types__(types) do
    check_types!(types)
    if tagged?(types), do: Keyword.values(types), else: types
  end

  defp tagged?(types), do: Enum.all?(types, &match?({tag, _} when is_atom(tag), &1))

  defp check_types!(types) do
    unless is_list(types) and types != [] and
             (Enum.all?(types, &is_atom/1) or tagged?(types)) do
      raise ArgumentError,
            "a oneof takes a non-empty :types list of members, or of tag: member pairs"
    end
  end

  @doc "The member for a tag (an atom, or its name as a string) among `tags`, or nil."
  def member_for_tag(tags, tag) when is_atom(tag) and not is_nil(tag) do
    Keyword.get(tags, tag)
  end

  def member_for_tag(tags, tag) when is_binary(tag) do
    Enum.find_value(tags, fn {key, member} -> if Atom.to_string(key) == tag, do: member end)
  end

  def member_for_tag(_tags, _tag), do: nil

  @doc false
  # The discriminator of a oneof with neither `tag:` nor `discr:`: only keyed
  # values cast.
  def no_member(_value), do: nil

  @doc """
  Defines a named OneOf module.

  Options are `use Dobro.Schema.OneOf`'s. The `do` block may hold `shared`,
  `discr/1` (unless `tag:` generates it) and other functions.
  """
  defmacro defoneof(module_name, opts) do
    build_defoneof(module_name, opts, nil, __CALLER__)
  end

  defmacro defoneof(module_name, opts, do: block) do
    build_defoneof(module_name, opts, block, __CALLER__)
  end

  defp build_defoneof(module_name, opts, block, env) do
    types = opts |> Keyword.fetch!(:types) |> resolve_types(env)
    tag = Keyword.get(opts, :tag)

    if Keyword.has_key?(opts, :shared) do
      raise ArgumentError, "defoneof :shared is a block: declare the fields in `shared do … end`"
    end

    discr = if defines_discr?(block), do: quote(do: &__MODULE__.discr/1)

    register_pending!(env, module_name, types, tag, block)

    use_opts =
      [types: types]
      |> then(&if(tag, do: Keyword.put(&1, :tag, tag), else: &1))
      |> then(&if(discr, do: Keyword.put(&1, :discr, discr), else: &1))

    quote do
      defmodule unquote(module_name) do
        use Dobro.Schema.OneOf, unquote(use_opts)

        unquote(block)
      end
    end
  end

  # A member named by its last name alone that no alias names is a sibling
  # in the host module, which may not be defined yet.
  defp resolve_types(types, env) when is_list(types) do
    Enum.map(types, fn
      {tag, member} when is_atom(tag) -> {tag, resolve_member(member, env)}
      member -> resolve_member(member, env)
    end)
  end

  defp resolve_types(types, _env), do: types

  defp resolve_member({:__aliases__, _, [name]} = ast, %Macro.Env{module: host} = env)
       when is_atom(name) and not is_nil(host) do
    unaliased = Module.concat([name])

    case Macro.expand(ast, env) do
      ^unaliased -> Module.concat(host, name)
      expanded -> expanded
    end
  end

  defp resolve_member({:__aliases__, _, _} = ast, env), do: Macro.expand(ast, env)
  defp resolve_member(other, _env), do: other

  defp defines_discr?(block) do
    block
    |> block_expressions()
    |> Enum.any?(fn
      {:def, _, [{:when, _, [{:discr, _, _} | _]} | _]} -> true
      {:def, _, [{:discr, _, _} | _]} -> true
      _ -> false
    end)
  end

  # So a schema expanding in the same host before it compiles (one that
  # extends a member) can see what the oneof shares. Members themselves read
  # the compiled oneof: a nested module expands only once those before it
  # are defined.
  defp register_pending!(%Macro.Env{module: nil}, _name, _types, _tag, _block), do: :ok

  defp register_pending!(%Macro.Env{module: host} = env, module_name, types, tag, block) do
    # Only literal members can be known while the host expands.
    if is_list(types) and
         Enum.all?(types, &(is_atom(&1) or match?({_, member} when is_atom(member), &1))) do
      full_name = full_name(host, module_name)

      fields =
        block
        |> block_expressions()
        |> Enum.flat_map(fn
          {:shared, _, [[do: shared]]} -> block_expressions(shared)
          _ -> []
        end)
        |> Macro.prewalk(fn
          {:__aliases__, _, _} = ast -> Macro.expand(ast, env)
          ast -> ast
        end)

      tags = if tagged?(types), do: types, else: []
      pending = %{fields: fields, tag: tag, tags: tags, types: __types__(types)}

      Module.register_attribute(host, @pending_attr, accumulate: false)
      map = Module.get_attribute(host, @pending_attr) || %{}
      Module.put_attribute(host, @pending_attr, Map.put(map, full_name, pending))
    end

    :ok
  end

  # As `defmodule` names a module nested in a host: an alias nests, an atom
  # does not.
  defp full_name(host, {:__aliases__, _, parts}), do: Module.concat([host | parts])
  defp full_name(_host, module) when is_atom(module), do: module

  @doc """
  Resolves the oneof a schema implements (`implements: Provision`) in the
  schema's env: an alias, a sibling oneof declared earlier in a host still
  being expanded, or a module.
  """
  def resolve_one_of(module, _env) when is_atom(module) and not is_nil(module), do: module

  def resolve_one_of({:__aliases__, _, parts} = ast, env) do
    expanded = Macro.expand(ast, env)

    if pending(expanded, env) do
      expanded
    else
      sibling =
        env.module
        |> module_and_ancestors()
        |> Enum.map(&Module.concat([&1 | parts]))
        |> Enum.find(&pending(&1, env))

      sibling || expanded
    end
  end

  def resolve_one_of(other, _env) do
    raise ArgumentError, "implements: expected a oneof module, got: #{Macro.to_string(other)}"
  end

  @doc """
  The field declarations `member` receives by implementing `one_of`: each
  shared field with its options, the tag field with the member's tag as its
  `default:`.
  """
  def implemented_fields(one_of, member, env) do
    %{fields: fields, tag: tag, tags: tags, types: types} = definition!(one_of, env)

    unless member in types do
      raise ArgumentError,
            "#{inspect(member)} implements #{inspect(one_of)}, which does not list it in its types"
    end

    member_tag = Enum.find_value(tags, fn {key, mod} -> if mod == member, do: key end)

    Enum.map(fields, fn
      {:field, meta, [^tag, type | rest]} when not is_nil(tag) ->
        opts = List.first(rest) || []

        unless is_list(opts) do
          raise ArgumentError,
                "#{inspect(one_of)}'s shared #{inspect(tag)} must take a literal option list"
        end

        {:field, meta, [tag, type, Keyword.put(opts, :default, member_tag)]}

      field ->
        field
    end)
  end

  @doc "The names of the fields `member` receives by implementing `one_of`."
  def implemented_field_names(one_of, env) do
    %{fields: fields} = definition!(one_of, env)
    for {:field, _, [name | _]} <- fields, do: name
  end

  defp definition!(one_of, env) do
    pending(one_of, env) || compiled_definition!(one_of)
  end

  defp compiled_definition!(one_of) do
    case Code.ensure_compiled(one_of) do
      {:module, _} ->
        unless function_exported?(one_of, :__one_of_shared__, 0) do
          raise ArgumentError, "implements: #{inspect(one_of)} is not a oneof"
        end

        fields =
          Enum.map(one_of.__one_of_shared__(), fn {name, {type, opts}} ->
            {:field, [], [name, Macro.escape(type), Macro.escape(opts)]}
          end)

        %{
          fields: fields,
          tag: one_of.__one_of_tag__(),
          tags: one_of.__one_of_tags__(),
          types: one_of.__one_of_types__()
        }

      {:error, _} ->
        raise ArgumentError,
              "implements: #{inspect(one_of)} is not a compiled oneof. " <>
                "Declare the oneof before the members that implement it."
    end
  end

  defp pending(one_of, env) do
    env.module
    |> module_and_ancestors()
    |> Enum.find_value(&pending_in(&1, one_of))
  end

  # An ancestor that is not being compiled has no pending oneofs.
  defp pending_in(host, one_of) do
    case Module.get_attribute(host, @pending_attr) do
      %{^one_of => pending} -> pending
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp module_and_ancestors(nil), do: []

  defp module_and_ancestors(mod) do
    parts = Module.split(mod)

    for n <- length(parts)..1//-1 do
      parts |> Enum.take(n) |> Module.concat()
    end
  end

  @doc """
  Refuses a member of a oneof with shared fields that does not implement it.
  Run once the project compiles (`@after_verify`), when every member has.
  """
  def check_members!(one_of) do
    if one_of.__one_of_shared__() != [] do
      for member <- one_of.__one_of_types__(), not implements?(member, one_of) do
        raise ArgumentError,
              "#{inspect(member)} is a member of #{inspect(one_of)}, which has shared fields, " <>
                "but does not implement it (`implements: #{inspect(one_of)}`)"
      end
    end

    :ok
  end

  # A member not defined yet is not judged: a module defined at runtime is
  # verified at once, before members declared after it.
  defp implements?(member, one_of) do
    not Code.ensure_loaded?(member) or
      (function_exported?(member, :__implements__, 0) and one_of in member.__implements__())
  end

  @doc """
  The shared fields' schema (`[{field, {type, opts}}]`), in declaration order;
  `[]` for a oneof without shared fields.
  """
  def shared_schema(one_of) when is_atom(one_of), do: one_of.__one_of_shared__()

  @doc "True when `module` was defined with `use Dobro.Schema.OneOf` or `defoneof`."
  def one_of?(module) when is_atom(module) do
    Dobro.Schema.Modules.elixir?(module) and match?({:module, _}, Code.ensure_compiled(module)) and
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

  defp block_expressions({:__block__, _, expressions}),
    do: Enum.flat_map(expressions, &block_expressions/1)

  defp block_expressions(nil), do: []
  defp block_expressions(expression), do: [expression]
end
