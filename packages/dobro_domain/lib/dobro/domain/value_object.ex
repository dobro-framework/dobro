defmodule Dobro.Domain.ValueObject do
  @moduledoc """
  Behaviour and macros for domain value objects.

  Use `Dobro.Domain.ValueObject.Singular` for single-field wrappers (email, URL)
  and `Dobro.Domain.ValueObject` with a `schema do` block for composite types.

  - `new/1` — validate at system boundaries
  - `load/1` — hydrate from persistence without validation
  - `value/1` — extract plain data for serialisation

  `use Dobro.Domain.ValueObject, blank_as_nil: true` makes a value whose every
  field is blank no value: `new/1` returns `{:ok, nil}` when each field the
  input could set is left out, `nil`, `""`, `[]`, only spaces (on a `trim: true`
  field), or a nested `blank_as_nil` value object that is itself blank. A form
  that always posts an optional section then sets it to nothing, not to an
  empty struct, so an aggregate's `changed?` sees no change. Defaults and
  computed fields do not count, and validation is skipped for a blank value, so
  its required fields raise no error.

  `prepare: :name` (or `{Module, :name}`) shapes the value object's own input
  before it is cast, for a rule one field follows from others (a plan for the
  purchaser covers the purchaser). The function takes the input, with its keys
  read as the fields' atoms, and returns it; values are not cast yet, so it
  reads them as a caller may send them. It runs in `new/1` only, after the
  blank check, and never on `load/1`: stored values are kept as they are.

  See the [package README](readme.html) for examples.
  """

  alias Dobro.Domain.Invariants
  alias Dobro.Domain.ValueObject.{BeforeCompile, Helpers}
  alias Dobro.Schema

  @type t :: any()
  @callback new(any()) :: {:ok, t()} | {:error, term()}
  @callback value(t()) :: any()
  @callback load(any()) :: t()
  @callback equal?(t(), t()) :: boolean()

  defmodule State do
    @moduledoc """
    Internal pipeline state holding the in-progress value object fields.
    """

    defstruct value: %{}
  end

  defprotocol ValueObjectValue do
    @spec value(term()) :: term()
    def value(vo)
  end

  def value(vo) when is_struct(vo), do: ValueObjectValue.value(vo)
  def value(nil), do: nil

  defmacro __using__(opts) do
    blank_as_nil = Keyword.get(opts, :blank_as_nil, false)
    prepare = opts |> Keyword.get(:prepare) |> expand_ref(__CALLER__)

    if prepare && !Dobro.Schema.FunctionRef.valid?(prepare) do
      raise ArgumentError,
            "prepare: on a value object must be :name, {Module, :name} or " <>
              "{Module, :name, args}, got: #{inspect(prepare)}"
    end

    quote do
      use Invariants
      use Schema

      @behaviour Dobro.Domain.ValueObject
      @before_compile Dobro.Domain.ValueObject

      @impl true
      def new(nil), do: nil

      @impl true
      def new(%{} = input), do: Helpers.new(__MODULE__, input)

      @impl true
      def value(vo) when is_struct(vo, __MODULE__), do: Helpers.value(vo)

      @impl true
      def value(nil), do: nil

      defoverridable value: 1

      def singular?, do: false
      defoverridable singular?: 0

      @doc false
      def __blank_as_nil__, do: unquote(blank_as_nil)

      @doc false
      def __prepare__, do: unquote(prepare)
    end
  end

  # A `{Module, :name}` reference arrives as quoted code; read its module as
  # the caller names it (`__MODULE__`, an alias).
  defp expand_ref({module, name}, env), do: {Macro.expand(module, env), name}

  defp expand_ref({:{}, _, [module, name, args]}, env),
    do: {Macro.expand(module, env), name, args}

  defp expand_ref(ref, _env), do: ref

  defmacro __before_compile__(env) do
    BeforeCompile.quote(env.module)
  end

  defmodule Singular do
    @moduledoc """
    A Value Object with a single :value field
    """
    defmacro __using__(opts) do
      type = Keyword.get(opts, :type, :string)
      required = Keyword.get(opts, :required, true)
      validate = Keyword.get(opts, :validate, [])

      quote do
        use Dobro.Domain.ValueObject

        schema enforce: true do
          field :value, unquote(type),
            required: unquote(required),
            validate: unquote(validate)
        end

        def singular?, do: true

        @impl true
        def new(input) when is_binary(input), do: new(%{value: input})

        @impl true
        def value(%__MODULE__{value: value}), do: value

        @after_compile {unquote(__MODULE__), :__define_dto_impl__}
      end
    end

    def __define_dto_impl__(env, _bytecode) do
      mod = env.module

      quoted =
        quote do
          defimpl Dobro.App.DataTransfer.DTO, for: unquote(mod) do
            def to_dto(%unquote(mod){} = vo), do: unquote(mod).value(vo)
          end
        end

      Code.eval_quoted(quoted, [], __ENV__)
    end
  end
end
