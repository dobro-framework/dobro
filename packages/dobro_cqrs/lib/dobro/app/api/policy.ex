defmodule Dobro.App.Api.Policy do
  @moduledoc """
  What a route requires of its actor.

  A route declares the **actions** it needs; the **resource** is its Api's
  context namespace (`{Fm.Tenants, :tenants}` → `"tenants"`), the same key as
  `namespace.route_name` route keys.

      route :get_tenant, query: …, policy: [:read, :manage]   # any listed action passes
      route :rename_tenant, command: …, policy: :manage       # one action

  Actions are freeform atoms (`:rename`, `:"categories/read"`). They must not
  contain `?` or be `*`, so they never collide with Rails policy actions
  (`show?`) or the wildcard.

  Two special policies are not grantable and stand alone:

    * `:public` — no actor needed
    * `:authenticated` — any signed-in actor
  """

  @special [:public, :authenticated]

  @typedoc "A route's normalised requirement."
  @type t :: :public | :authenticated | [String.t()]

  @doc """
  Normalises a route's `policy:` (one action, or a list of which any passes) at
  compile time.

  Raises `ArgumentError` when neither or both are given, or an action is invalid.
  """
  @spec normalize!(keyword(), atom()) :: t()
  def normalize!(opts, route_name) do
    if Keyword.has_key?(opts, :policies) do
      raise ArgumentError,
            "route #{inspect(route_name)}: `policies:` is not an option; use `policy:` " <>
              "with one action or a list"
    end

    case Keyword.fetch(opts, :policy) do
      :error -> raise ArgumentError, "route #{inspect(route_name)} must declare `policy:`"
      {:ok, policy} -> normalize_list!(List.wrap(policy), route_name)
    end
  end

  defp normalize_list!([special], _route_name) when special in @special, do: special

  defp normalize_list!([], route_name) do
    raise ArgumentError, "route #{inspect(route_name)} has an empty `policy:` list"
  end

  defp normalize_list!(actions, route_name) do
    Enum.map(actions, fn
      special when special in @special ->
        raise ArgumentError,
              "route #{inspect(route_name)}: #{inspect(special)} cannot be combined with other policies"

      action when is_atom(action) ->
        name = Atom.to_string(action)

        if valid_action?(name) do
          name
        else
          raise ArgumentError,
                "route #{inspect(route_name)}: invalid action #{inspect(action)} " <>
                  "(actions must not be empty, contain `?` or be `*`)"
        end

      other ->
        raise ArgumentError,
              "route #{inspect(route_name)}: policy must be an atom, got #{inspect(other)}"
    end)
    |> Enum.uniq()
  end

  @doc "Whether `name` can be a route action."
  @spec valid_action?(String.t()) :: boolean()
  def valid_action?(name) when is_binary(name) do
    name != "" and name != "*" and not String.contains?(name, "?") and
      not String.contains?(name, "*")
  end

  def valid_action?(_), do: false

  @doc """
  The resource key for an Api's context: the namespace of
  `{Module, :namespace}`, or the module name after its root, underscored.
  """
  @spec namespace(term()) :: String.t()
  def namespace({_context, namespace}), do: to_string(namespace)

  def namespace(context) when is_atom(context) and not is_nil(context) do
    context
    |> Module.split()
    |> Enum.slice(1..-1//1)
    |> Enum.map_join("_", &String.downcase/1)
  end

  def namespace(_), do: "unknown"

  @doc """
  A route's requirement as `{resource, policy}`, read from the Api's
  reflection. `type` is `:command` or `:query`.
  """
  @spec requirement(module(), :command | :query, atom()) :: {String.t(), t()} | nil
  def requirement(api_module, type, name) do
    entry =
      case type do
        :command -> api_module.__commands__(name)
        :query -> api_module.__queries__(name)
      end

    case entry do
      {_mod, opts} -> {namespace(api_module.__context__()), Keyword.fetch!(opts, :policy)}
      nil -> nil
    end
  end
end
