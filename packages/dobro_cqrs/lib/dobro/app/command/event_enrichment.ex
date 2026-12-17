defmodule Dobro.App.Command.EventEnrichment do
  @moduledoc """
  Enriches domain events during command commit.

  `stamp_metadata/4` sets each event's envelope (`Dobro.Domain.Messages.EventMetadata`):
  correlation and causation from the command's message identity, the tenant from
  the commit's tenant context (nil under a global context), the actor as plain
  data (`type`, `id`, `name`) and the time. The framework knows no "author": the
  application interprets the actor.

  `enrich/4` fills an event payload's aggregate identity fields from the saved
  aggregate, so an event raised before a database-assigned id exists carries
  it. That is the only change a commit makes to a payload: a payload field is
  domain state, and tenancy and provenance are not.
  """

  alias Dobro.App.Auth.SystemActor
  alias Dobro.App.Auth.TenantContext
  alias Dobro.Domain.Messages.EventMetadata
  alias Dobro.Infra.Data.WriteRepo.UnitOfWork

  @doc """
  Sets every event's `metadata` from the command that raised it.

  `message_identity` is the command's: its `id` becomes the events'
  `causation_id`, and its `correlation_id` (or, when it has none, its `id`)
  their `correlation_id`. `tenant` is the commit's tenant context, or nil.
  Options: `:actor` (the execution-context actor; `nil` records an
  `"anonymous"` actor and a `SystemActor` a `"system"` one) and `:occurred_at`
  (defaults to now).

  Events without a `metadata` field (ad-hoc structs) are left as they are.
  """
  @spec stamp_metadata([term()], map(), TenantContext.t() | nil, keyword()) :: [term()]
  def stamp_metadata(events, message_identity, tenant, opts \\ []) do
    command_id = Map.get(message_identity, :id)

    metadata =
      EventMetadata.new!(%{
        correlation_id: Map.get(message_identity, :correlation_id) || command_id,
        causation_id: command_id,
        tenant_id: tenant_id(tenant),
        actor: actor_data(Keyword.get(opts, :actor)),
        occurred_at: Keyword.get_lazy(opts, :occurred_at, &DateTime.utc_now/0)
      })

    Enum.map(events, fn
      %{__struct__: _, metadata: _} = event -> %{event | metadata: metadata}
      event -> event
    end)
  end

  defp tenant_id(%TenantContext{id: id}), do: id
  defp tenant_id(_), do: nil

  defp actor_data(nil), do: %{type: "anonymous"}
  defp actor_data(%SystemActor{}), do: %{type: "system"}

  defp actor_data(%{} = actor) do
    %{
      type: actor_type(Map.get(actor, :type)),
      id: Map.get(actor, :id),
      name: present(Map.get(actor, :name)) || display_name(actor)
    }
  end

  defp actor_type(nil), do: "unknown"
  defp actor_type(type), do: to_string(type)

  @doc """
  An actor's display name: the first and last name, falling back to the
  username (then the email) when both are blank.
  """
  @spec display_name(map()) :: String.t() | nil
  def display_name(actor) do
    full_name =
      [:first_name, :last_name]
      |> Enum.map(&present(Map.get(actor, &1)))
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")

    present(full_name) || present(Map.get(actor, :username)) || present(Map.get(actor, :email))
  end

  defp present(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp present(_), do: nil

  @doc "Fills blank aggregate identity fields on event payloads from the saved aggregate."
  @spec enrich([term()], term(), UnitOfWork.t(), TenantContext.t() | nil) :: [term()]
  def enrich(events, _message_identity, unit_of_work, _tenant \\ nil) do
    Enum.map(events, &enrich_event_payload(&1, unit_of_work))
  end

  @doc """
  Merges an identity map onto an aggregate struct (immutable identity fields).

  Used after optional-load creates so natural-key identity from the command is
  present before persist / event enrichment.
  """
  @spec stamp_identity(term(), map() | nil) :: term()
  def stamp_identity(aggregate, identity) when is_map(identity) and map_size(identity) > 0 do
    Enum.reduce(identity, aggregate, fn {key, value}, acc ->
      key = if is_atom(key), do: key, else: String.to_existing_atom(to_string(key))

      if is_nil(value) do
        acc
      else
        Map.put(acc, key, identity_value(aggregate, key, value))
      end
    end)
  rescue
    ArgumentError ->
      aggregate
  end

  def stamp_identity(aggregate, _), do: aggregate

  # The command's identity holds a contract (or a plain map) where the
  # aggregate's field holds a value object: load it as that value object.
  defp identity_value(%{__struct__: aggregate_module}, key, value) when is_map(value) do
    with true <- function_exported?(aggregate_module, :__schema__, 1),
         {type, _opts} when is_atom(type) <- aggregate_module.__schema__(key),
         false <- is_struct(value, type),
         true <- Code.ensure_loaded?(type) and function_exported?(type, :load, 1),
         {:ok, loaded} <- type.load(plain(value)) do
      loaded
    else
      _ -> value
    end
  end

  defp identity_value(_aggregate, _key, value), do: value

  defp plain(%{__struct__: _} = value), do: Map.from_struct(value)
  defp plain(value), do: value

  defp enrich_event_payload(%{payload: payload} = event, %{aggregate: aggregate})
       when is_map(payload) and not is_nil(aggregate) do
    payload =
      Enum.reduce(identity_attrs(aggregate), payload, fn {field, value}, acc ->
        put_if_blank(acc, field, value)
      end)

    %{event | payload: payload}
  end

  defp enrich_event_payload(event, _), do: event

  # Only a blank field the payload already has is filled: a plain map gets
  # nothing it did not carry.
  defp put_if_blank(payload, _field, nil), do: payload

  defp put_if_blank(payload, field, value) when is_map(payload) do
    if Map.has_key?(payload, field) and is_nil(Map.get(payload, field)) do
      Map.put(payload, field, value)
    else
      payload
    end
  end

  defp identity_attrs(%{__struct__: mod} = aggregate) do
    fields =
      if function_exported?(mod, :__identity_fields__, 0) do
        mod.__identity_fields__()
      else
        [:id]
      end

    Enum.map(fields, fn field -> {field, Map.get(aggregate, field)} end)
  end

  defp identity_attrs(_), do: []
end
