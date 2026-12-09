defmodule Dobro.Schema do
  @moduledoc """
  Macros for schemas.

  ## Named schemas

  Use `defschema/1-3` for a nested field-bag module (no `new`/`cast`):

      defschema Fields do
        field :name, :string, required: true
        field :count, :integer, default: 0
      end

  ## Inline schemas

  Use `schema/1-2` when the fields belong to the current module (aggregates,
  standalone schema modules):

      use Dobro.Schema

      schema do
        field :name, :string, required: true
      end

  ## Extends

  Share field definitions with `extends:`:

      defschema Fields do
        field :name, :string, required: true
        field :count, :integer, default: 0
      end

      defschema Create, extends: Fields

      defschema Update, extends: Fields do
        field :note, :string
        field :count, :integer, required: true
      end

  Inherited fields are copied into the child schema. Child `field/3` declarations
  override parent fields with the same name.

  To change only some options of inherited fields, `configure/2` them rather
  than declaring them again:

      defcontract OfficeAddress, extends: Address do
        configure [:address_line1, :town, :postcode], required: true
        configure :postcode, validate: [{:format, "^[A-Z0-9 ]+$"}]
      end

  Its options are merged into each named field's, the child's winning per
  option: `validate:` is replaced, not added to. It changes only fields the
  schema inherits through `extends:` (not those a oneof gives it, which are its
  members' common shape), and a field the child declares itself takes its
  options there.

  Define the parent before any child that extends it. `defcontract` is built on
  `defschema` and adds `new`/`cast`.

  ## Field options

  Common opts on `field/3`:

  - `required: true` — reject nil / empty string / empty list
  - `trim: true` — trim leading/trailing whitespace on assign (strings only);
    blank-after-trim becomes absent like `""` (opt-in; not applied on hydrate)
  - `validate: [...]` — primitive validators (e.g. `:presence`, `{:min_length, n}`;
    `{:min, n}` / `{:max, n}` on integers and decimals, failing with `:too_small` /
    `:too_large`; `{:max_scale, n}` on decimals, at most n decimal places, failing
    with `:too_many_decimal_places`). Nil passes: presence is `required:`'s job
  - `immutable: true` — reject assign after creation
  - `default: value` — struct default
  - `computed: ref` — the field is derived, never taken from input. After the
    input is assigned (and only when it cast without errors), `ref` is called
    with the cast values (a map) and its result is the field's value, before
    validations and invariants run. Loading trusts the stored value.
  - `prepare: ref` — on a field holding a nested schema (or a list of them):
    shapes each child's input before the child is cast. `ref` is called with
    `(child_input, parent_input)` and returns the child input, so the parent
    can set a field of its child (`prepare: {Amount, :in_category,
    ["arrangements/coffin"]}`). The child input is normalised first (a struct
    becomes a map, string keys become atoms); nil and non-map values pass
    through untouched. It always runs, so it overwrites what the input sent.
  - `generate: ref` — fills the field when the input leaves it blank (nil or
    ""), by calling `ref` with no arguments; a value the input sends is kept
    and cast as usual. The field then satisfies `required:`, and GraphQL
    projects it as a nullable input. It is for a create command's identity:
    `field :id, :uuid, generate: {Dobro.Domain.Id, :generate}`. Unlike
    `default:` (a static struct default) it runs per cast, and unlike
    `computed:` it takes input.

  `computed:`, `prepare:` and `generate:` name a function with `Dobro.Schema.FunctionRef`:
  `:name` (this module), `{Module, :name}` or `{Module, :name, args}`, where
  `args` are appended after the option's own arguments.

  ## Inline nested schemas

  For one-off nested shapes (Ecto-style embeds), pass a `do` block to `field/3`:

      defcontract SendNotificationParams do
        field :schedule, Schedule do
          field :offset_value, :integer, required: true
          field :offset_unit, :string
        end
      end

  This defines `SendNotificationParams.Schedule` (a nested `defschema` or
  `defcontract` matching the parent) and registers `field :schedule, Schedule`.
  Prefer a top-level `defschema`/`defcontract` when the shape is reused.

  Inside a `schema` block you can also call `extend/2` directly when you need
  inherited fields inserted mid-block (e.g. after an aggregate `:version` field).
  """

  @pending_fields_attr :__dobro_schema_fields__

  defmacro __using__(opts) do
    defaults = Keyword.get(opts, :defaults, [])
    mod = __CALLER__.module

    quote do
      @dobro_schema_use_defaults unquote(defaults)
      import Dobro.Schema, only: [schema: 1, schema: 2, defschema: 1, defschema: 2, defschema: 3]
      Dobro.Schema.ensure_pending_fields_attr!(unquote(mod))
    end
  end

  defmacro defschema(module_name, opts, do: block) when is_list(opts) do
    build_defschema(module_name, block, __CALLER__, opts)
  end

  defmacro defschema(module_name, do: block) do
    build_defschema(module_name, block, __CALLER__, [])
  end

  defmacro defschema(module_name, opts) when is_list(opts) do
    build_defschema(module_name, nil, __CALLER__, opts)
  end

  defmacro defschema(module_name) do
    build_defschema(module_name, nil, __CALLER__, [])
  end

  defmacro schema(opts \\ [], do: block) do
    {extends, opts} = Keyword.pop(opts, :extends)
    {implements, opts} = Keyword.pop(opts, :implements)
    schema_defaults = Keyword.get(opts, :defaults, [])
    except = field_names_in(block)
    {one_ofs, implemented} = implemented_fields(implements, __CALLER__, except)

    body =
      case extends do
        nil ->
          block

        parent ->
          parent_mod = resolve_schema_module(parent, __CALLER__)
          {block, configures} = split_configures(block)

          quote do
            extend(unquote(parent_mod),
              except: unquote(except),
              configure: unquote(configures)
            )

            unquote(block)
          end
      end

    body =
      quote do
        Module.put_attribute(__MODULE__, :dobro_implements, unquote(one_ofs))
        unquote({:__block__, [], implemented})
        unquote(body)
      end

    quote do
      use_defaults = Module.get_attribute(__MODULE__, :dobro_schema_use_defaults, [])
      defaults = Keyword.merge(use_defaults, unquote(schema_defaults))

      Module.register_attribute(__MODULE__, :schema, accumulate: true)
      Module.register_attribute(__MODULE__, :fields, accumulate: true)
      Module.put_attribute(__MODULE__, :defaults, defaults)

      import Dobro.Schema
      import Dobro.Schema.TypeHelpers

      unquote(body)

      # Keys a using module keeps on the struct but not in its schema (a
      # query's `__meta__`): not cast, validated or listed in `__fields__`.
      defstruct Dobro.Schema.__struct_fields__(@fields, @schema) ++
                  (Module.get_attribute(__MODULE__, :dobro_struct_extras) || [])

      @before_compile {unquote(__MODULE__), :__before_compile__}
    end
  end

  @doc """
  Injects fields from a parent schema into the current schema block.

  Prefers a compiled parent `__schema__/0`. While the host module is still
  expanding, falls back to field ASTs registered via `register_pending_fields!/3`
  (used by `defschema` so aggregate `state extends:` can see sibling schemas).
  """
  defmacro extend(parent, opts \\ []) do
    except = Keyword.get(opts, :except, [])
    configures = Keyword.get(opts, :configure, [])
    parent_mod = resolve_schema_module(parent, __CALLER__)

    field_asts =
      parent_mod
      |> field_asts_for(__CALLER__)
      |> Enum.reject(fn
        {:field, _, [name | _]} when is_atom(name) -> name in except
        _ -> false
      end)
      |> apply_configures(configures, parent_mod)

    {:__block__, [], field_asts}
  end

  @doc """
  Changes options of fields the schema inherits through `extends:`, merging
  `opts` into each named field's (the child's value wins per option):

      configure [:address_line1, :town], required: true

  See "Extends" in the module doc.
  """
  defmacro configure(_names, _opts) do
    raise ArgumentError,
          "configure/2 changes a field the schema inherits: use it in a schema with `extends:` " <>
            "(#{Path.relative_to_cwd(__CALLER__.file)}:#{__CALLER__.line})"
  end

  @doc false
  # Takes the `configure/2` calls out of a schema block: the block without
  # them, and each as `{[name], opts}` for `extend/2`'s `configure:`.
  def split_configures(block) do
    {configures, rest} =
      block
      |> block_expressions()
      |> Enum.split_with(&match?({:configure, _, [_, _]}, &1))

    configures =
      Enum.map(configures, fn {:configure, _, [names, opts]} ->
        names = List.wrap(names)

        unless Enum.all?(names, &is_atom/1) and Keyword.keyword?(opts) do
          raise ArgumentError,
                "configure/2 takes a field name or a list of them, and a literal option list, " <>
                  "got: #{Macro.to_string(names)}, #{Macro.to_string(opts)}"
        end

        {names, opts}
      end)

    {{:__block__, [], rest}, configures}
  end

  defp apply_configures(field_asts, [], _parent), do: field_asts

  defp apply_configures(field_asts, configures, parent) do
    inherited = for {:field, _, [name | _]} <- field_asts, do: name

    for {names, _opts} <- configures, name <- names, name not in inherited do
      raise ArgumentError,
            "configure: #{inspect(parent)} gives this schema no field #{inspect(name)} to " <>
              "configure (a field the schema declares itself takes its options there)"
    end

    configured = for {names, _opts} <- configures, name <- names, uniq: true, do: name

    Enum.map(field_asts, fn
      {:field, meta, [name, type | rest]} when is_atom(name) ->
        if name in configured do
          opts =
            Enum.reduce(configures, field_opts(rest, parent, name), fn {names, configure_opts},
                                                                       opts ->
              if name in names, do: Keyword.merge(opts, configure_opts), else: opts
            end)

          {:field, meta, [name, type, opts]}
        else
          {:field, meta, [name, type | rest]}
        end

      other ->
        other
    end)
  end

  defp field_opts([], _parent, _name), do: []

  defp field_opts([opts], parent, name) do
    if Keyword.keyword?(opts) do
      opts
    else
      raise ArgumentError,
            "configure: #{inspect(parent)}'s #{inspect(name)} must take a literal option list"
    end
  end

  defmacro field(name, type, opts \\ []) do
    {block, opts} = Keyword.pop(opts, :do)

    if block do
      inline_nested_field(name, type, opts, block, __CALLER__)
    else
      # Read @defaults when this body runs (after schema/1 sets it), not at macro
      # expansion time — expansion of nested field calls can precede evaluation of
      # the Module.put_attribute call that stores use/schema defaults.
      quote bind_quoted: [name: name, type: type, opts: opts] do
        defaults = Module.get_attribute(__MODULE__, :defaults, [])
        opts = Keyword.merge(defaults, opts)
        Dobro.Schema.__field__(name, type, opts, __ENV__)
      end
    end
  end

  defp inline_nested_field(name, type, opts, block, env) do
    kind = Module.get_attribute(env.module, :dobro_schema_kind) || :schema

    define =
      case kind do
        :contract ->
          quote do
            require Dobro.Contract
            Dobro.Contract.defcontract(unquote(type), do: unquote(block))
          end

        _schema ->
          quote do
            defschema(unquote(type), do: unquote(block))
          end
      end

    quote do
      unquote(define)
      field(unquote(name), unquote(type), unquote(opts))
    end
  end

  def __field__(name, type, opts, %Macro.Env{module: module}) do
    for option <- [:computed, :prepare, :generate], Keyword.has_key?(opts, option) do
      Dobro.Schema.FunctionRef.validate!(Keyword.fetch!(opts, option), option, name)
    end

    Module.put_attribute(module, :schema, {name, {type, opts}})
    Module.put_attribute(module, :fields, name)
  end

  @doc """
  A struct of `module` holding exactly `values`: every other field is nil,
  not its `default:`. Loading uses it, as stored values are trusted.
  """
  def loaded_struct(module, values) do
    blank = Map.new(module.__fields__(), &{&1, nil})
    struct(module, Map.merge(blank, values))
  end

  @doc false
  # The struct's keys, each with its field's `default:` (nil without one), so
  # a new value starts from its declared defaults.
  def __struct_fields__(fields, schema) do
    Enum.map(fields, fn name ->
      case List.keyfind(schema, name, 0) do
        {^name, {_type, opts}} -> {name, Keyword.get(opts, :default)}
        nil -> name
      end
    end)
  end

  @doc false
  def resolve_schema_module(extends_ast, env) do
    do_resolve_schema_module(extends_ast, env)
  end

  @doc false
  def ensure_pending_fields_attr!(host_mod) when is_atom(host_mod) do
    Module.register_attribute(host_mod, @pending_fields_attr, accumulate: false)

    if Module.get_attribute(host_mod, @pending_fields_attr) == nil do
      Module.put_attribute(host_mod, @pending_fields_attr, %{})
    end

    :ok
  end

  @doc false
  def register_pending_fields!(host_mod, schema_mod, field_asts)
      when is_atom(host_mod) and is_atom(schema_mod) and is_list(field_asts) do
    ensure_pending_fields_attr!(host_mod)
    map = Module.get_attribute(host_mod, @pending_fields_attr) || %{}
    Module.put_attribute(host_mod, @pending_fields_attr, Map.put(map, schema_mod, field_asts))
    :ok
  end

  @doc false
  def field_asts_for(parent, env) do
    env.module
    |> module_and_ancestors()
    |> Enum.find_value(&pending_fields(&1, parent))
    |> case do
      nil -> fields_from_compiled_parent!(parent)
      fields -> fields
    end
  end

  # The oneofs a schema implements, and the fields it receives from them,
  # which its own block may not declare again.
  defp implemented_fields(nil, _env, _declared), do: {[], []}

  defp implemented_fields(implements, env, declared) do
    member = env.module
    one_ofs = implements |> List.wrap() |> Enum.map(&Dobro.Schema.OneOf.resolve_one_of(&1, env))

    fields =
      Enum.flat_map(one_ofs, &Dobro.Schema.OneOf.implemented_fields(&1, member, env))

    for {:field, _, [name | _]} <- fields, name in declared do
      raise ArgumentError,
            "#{inspect(member)} declares #{inspect(name)}, which it receives from " <>
              "the oneof it implements"
    end

    {one_ofs, fields}
  end

  @doc """
  The fields of `module` that hold `type`, or a list or non-null of it (at
  any depth), in declaration order.
  """
  def fields_of_type(module, type) do
    module.__schema__()
    |> Enum.reverse()
    |> Enum.flat_map(fn {field, {field_type, _opts}} ->
      if holds_type?(field_type, type), do: [field], else: []
    end)
  end

  defp holds_type?(%Dobro.Schema.ListOf{of_type: of_type}, type), do: holds_type?(of_type, type)
  defp holds_type?(%Dobro.Schema.NonNull{of_type: of_type}, type), do: holds_type?(of_type, type)
  defp holds_type?(field_type, type), do: field_type == type

  defp build_defschema(module_name, block, env, opts) do
    {kind, opts} = Keyword.pop(opts, :kind, :schema)
    {schema_block, module_block} = split_schema_block(block)
    full_name = defined_module(module_name, env)
    schema_opts = rewrite_extends_opt(opts, env)

    register_pending_fields!(
      env.module,
      full_name,
      pending_field_asts(schema_block, schema_opts, full_name, env)
    )

    quote do
      defmodule unquote(module_name) do
        use Dobro.Schema

        # Must be a macro: `@attr` is not visible to later macros in this body.
        Dobro.Schema.__set_schema_kind__(unquote(kind))

        schema(unquote(schema_opts), do: unquote(schema_block))
        unquote(module_block)
      end
    end
  end

  @doc false
  defmacro __set_schema_kind__(kind) do
    Module.put_attribute(__CALLER__.module, :dobro_schema_kind, kind)
    quote do: :ok
  end

  defp rewrite_extends_opt(opts, env) do
    opts = Keyword.drop(opts, [:kind])

    opts =
      case Keyword.pop(opts, :extends) do
        {nil, rest} ->
          rest

        {extends_ast, rest} ->
          Keyword.put(rest, :extends, resolve_schema_module(extends_ast, env))
      end

    case Keyword.pop(opts, :implements) do
      {nil, rest} ->
        rest

      {implements, rest} ->
        one_ofs =
          implements |> List.wrap() |> Enum.map(&Dobro.Schema.OneOf.resolve_one_of(&1, env))

        Keyword.put(rest, :implements, one_ofs)
    end
  end

  defp pending_field_asts(schema_block, schema_opts, member, env) do
    # A schema that extends another holds its configured fields, never the
    # `configure/2` calls, so one that extends it in turn receives them.
    {schema_block, configures} = split_configures(schema_block)
    child = block_expressions(schema_block)
    except = field_names_in(schema_block)

    inherited =
      case Keyword.get(schema_opts, :extends) do
        nil ->
          []

        parent when is_atom(parent) ->
          parent
          |> field_asts_for(env)
          |> Enum.reject(fn
            {:field, _, [name | _]} when is_atom(name) -> name in except
            _ -> false
          end)
          |> apply_configures(configures, parent)
      end

    implemented =
      schema_opts
      |> Keyword.get(:implements, [])
      |> Enum.flat_map(&Dobro.Schema.OneOf.implemented_fields(&1, member, env))

    implemented ++ inherited ++ child
  end

  defp module_and_ancestors(nil), do: []

  defp module_and_ancestors(mod) do
    parts = Module.split(mod)

    for n <- length(parts)..1//-1 do
      parts |> Enum.take(n) |> Module.concat()
    end
  end

  defp pending_fields(nil, _parent), do: nil

  defp pending_fields(host_mod, parent) do
    case Module.get_attribute(host_mod, @pending_fields_attr) do
      %{^parent => fields} when is_list(fields) -> fields
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp fields_from_compiled_parent!(parent) do
    # A parent in another file may still be compiling: wait for it.
    _ = Code.ensure_compiled(parent)

    unless function_exported?(parent, :__schema__, 0) do
      raise ArgumentError,
            "schema extends: #{inspect(parent)} is not a compiled schema module. " <>
              "Define the parent schema before schemas that extend it."
    end

    parent.__schema__()
    |> Enum.reverse()
    |> Enum.map(fn {name, {type, opts}} ->
      quote do
        field(unquote(name), unquote(Macro.escape(type)), unquote(Macro.escape(opts)))
      end
    end)
  end

  # The module `defschema Name` defines: a single segment nests under the
  # caller, as `defmodule` nests it; more segments or an atom name it whole.
  defp defined_module(atom, _env) when is_atom(atom) and not is_nil(atom), do: atom

  defp defined_module({:__aliases__, _, [one]}, env) when is_atom(one),
    do: Module.concat(env.module, one)

  defp defined_module({:__aliases__, _, parts}, _env) when is_list(parts),
    do: Module.concat(parts)

  # Already-resolved module atoms (from `defschema` / `state`) pass through.
  defp do_resolve_schema_module(atom, _env) when is_atom(atom) and not is_nil(atom) do
    if atom |> Atom.to_string() |> String.starts_with?("Elixir.") do
      atom
    else
      raise ArgumentError,
            "schema extends: expected a module, got: #{inspect(atom)}"
    end
  end

  # A single segment the caller has not aliased names a sibling, nested under
  # the caller as `defschema` nests it; any other name expands as the caller
  # sees it, aliases included (`extends: SharedContracts.Address`).
  defp do_resolve_schema_module({:__aliases__, _, [one]} = ast, env) when is_atom(one) do
    expanded = Macro.expand(ast, env)
    if expanded == Module.concat([one]), do: Module.concat(env.module, one), else: expanded
  end

  defp do_resolve_schema_module({:__aliases__, _, parts} = ast, env) when is_list(parts) do
    Macro.expand(ast, env)
  end

  defp do_resolve_schema_module(other, _env) do
    raise ArgumentError,
          "schema extends: expected a module, got: #{Macro.to_string(other)}"
  end

  defp field_names_in(schema_block) do
    schema_block
    |> block_expressions()
    |> Enum.flat_map(fn
      {:field, _, [name | _]} when is_atom(name) -> [name]
      _ -> []
    end)
  end

  defp split_schema_block(block) do
    {schema_exprs, module_exprs} =
      block
      |> block_expressions()
      |> Enum.split_with(&schema_expression?/1)

    {{:__block__, [], schema_exprs}, {:__block__, [], module_exprs}}
  end

  @doc false
  # What belongs in a schema block rather than its module's body.
  def schema_expression?({:field, _, _}), do: true
  def schema_expression?({:configure, _, _}), do: true
  def schema_expression?(_expression), do: false

  # Flatten nested blocks so callers can `unquote` a field `__block__` into
  # `defschema`/`defcontract` without losing fields to the non-field split.
  defp block_expressions({:__block__, _, expressions}) do
    Enum.flat_map(expressions, &block_expressions/1)
  end

  defp block_expressions(nil), do: []
  defp block_expressions(expression), do: [expression]

  defmodule TypeHelpers do
    @moduledoc """
    Additional helper macros for describing schemata:
      - list_of
      - one_of
      - one_of_input
      - non_null
    """
    alias Dobro.Schema.{ListOf, NonNull, OneOf, OneOfInput}

    defmacro list_of(type_ast) do
      quote do
        ListOf.new(unquote(type_ast))
      end
    end

    @doc """
    Declares that a value is exactly one of `type_asts`, discriminated by `discr_fn`.

    Prefer this, `defoneof/3`, or `use Dobro.Schema.OneOf` over transport-specific
    encodings.
    """
    defmacro one_of(type_asts, discr_fn) do
      quote do
        OneOf.new(
          unquote(type_asts),
          unquote(discr_fn)
        )
      end
    end

    @doc """
    Declares an exclusive keyed variant map (exactly one named variant).

    Prefer `one_of/2` or `defoneof/3` on contracts — transports such as GraphQL
    synthesize keyed `@oneOf` inputs from those. Use this only when keyed
    exclusivity is intentional at the schema layer.
    """
    defmacro one_of_input(variants) do
      quote do
        OneOfInput.new(unquote(variants))
      end
    end

    defmacro non_null(type_ast) do
      quote do
        NonNull.new(unquote(type_ast))
      end
    end
  end

  defmacro __before_compile__(env) do
    implements = Module.get_attribute(env.module, :dobro_implements) || []

    quote do
      @type t :: %__MODULE__{}

      def __schema__, do: @schema
      def __schema__(key) when is_atom(key), do: Keyword.get(__schema__(), key)
      def __schema__!(key) when is_atom(key), do: Keyword.fetch!(__schema__(), key)
      def __fields__, do: @fields

      @doc false
      # The oneofs whose shared fields this schema received (`implements:`).
      def __implements__, do: unquote(implements)

      def type_for(field) do
        case Keyword.get(@schema, field, nil) do
          nil ->
            {:error,
             Dobro.Error.new(:field_not_found,
               description: "#{field} is not found on #{__MODULE__}"
             )}

          {type, _opts} ->
            {:ok, type}
        end
      end
    end
  end

  defmodule ListOf do
    @moduledoc """
    Describes a type that is a list of +of_type+
    """
    defstruct [:of_type]

    def new(of_type) do
      struct(__MODULE__, %{of_type: of_type})
    end
  end

  defmodule NonNull do
    @moduledoc """
    Describes a type whose value must be present (not nil or empty string).
    """
    defstruct [:of_type]

    def new(of_type) do
      struct(__MODULE__, %{of_type: of_type})
    end
  end
end
