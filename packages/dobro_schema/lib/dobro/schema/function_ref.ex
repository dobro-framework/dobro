defmodule Dobro.Schema.FunctionRef do
  @moduledoc """
  A field option that names a function: `computed:`, `prepare:` and `generate:`.

  Field options are kept in `@schema` and escaped into `__schema__/0` (and
  copied by `extends:`), so they cannot hold anonymous functions. A reference
  takes one of the forms Dobro already uses to name a function:

    * `:name` — a function in the schema's own module, as `invariant :name`
      and `handle Query, :name` do;
    * `{Module, :name}` — a function in another module, as a subscription's
      `topic:` does;
    * `{Module, :name, args}` — the same, with the literal `args` appended
      after the option's own arguments (the usual Elixir MFA).

  A malformed reference raises when the schema compiles. A reference to a
  function that does not exist raises, naming the field, when it is first
  called.
  """

  @type t :: atom() | {module(), atom()} | {module(), atom(), list()}

  @doc """
  Raises `ArgumentError` unless `ref` is a function reference. Called when a
  field declares the option.
  """
  @spec validate!(term(), atom(), atom()) :: :ok
  def validate!(ref, option, field) do
    if valid?(ref) do
      :ok
    else
      raise ArgumentError,
            "#{option}: on field #{inspect(field)} must be :name, {Module, :name} " <>
              "or {Module, :name, args}, got: #{inspect(ref)}"
    end
  end

  @doc "Whether `ref` is a function reference."
  @spec valid?(term()) :: boolean()
  def valid?(name) when is_atom(name) and not is_nil(name) and not is_boolean(name), do: true
  def valid?({module, name}) when is_atom(module) and is_atom(name), do: true

  def valid?({module, name, args}) when is_atom(module) and is_atom(name) and is_list(args),
    do: true

  def valid?(_), do: false

  @doc """
  Calls the function `ref` names with `args` (then any extra args the
  reference carries). `owner` is the module a bare `:name` belongs to.
  """
  @spec call(t(), module(), list(), keyword()) :: term()
  def call(ref, owner, args, context \\ []) do
    {module, name, extra} = resolve(ref, owner)
    all_args = args ++ extra
    arity = length(all_args)

    unless Code.ensure_loaded?(module) and function_exported?(module, name, arity) do
      raise ArgumentError,
            "#{context[:option] || "function reference"}" <>
              field_suffix(context[:field]) <>
              " names #{inspect(module)}.#{name}/#{arity}, which is not defined"
    end

    apply(module, name, all_args)
  end

  defp resolve({module, name}, _owner), do: {module, name, []}
  defp resolve({module, name, args}, _owner), do: {module, name, args}
  defp resolve(name, owner) when is_atom(name), do: {owner, name, []}

  defp field_suffix(nil), do: ""
  defp field_suffix(field), do: " on field #{inspect(field)}"
end
