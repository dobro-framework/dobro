defmodule Dobro.App.ExecutionContext do
  @moduledoc """
  ExecutionContext holds context information for executing use cases
  """

  use TypedStruct

  alias Dobro.App.Auth.{AuthContext, GlobalContext, SystemActor, TenantContext}
  alias Dobro.App.Selection
  alias Dobro.Domain.Messages.MessageIdentity

  typedstruct do
    field :auth_context, AuthContext.t(), default: nil
    field :tenant, TenantContext.t() | GlobalContext.t(), default: nil
    field :selection, Selection.t(), default: nil
    # The message this call is made on behalf of (an event a handler or a job
    # reacts to): a command run with the context takes its correlation from
    # it and names it as its cause (`caused_by/2`).
    field :causation, MessageIdentity.t() | nil, default: nil
    # Values the host application carries with a call (e.g. the client's IP,
    # or a switch its own middleware reads). Dobro never reads them.
    field :assigns, map(), default: %{}
  end

  def new(%__MODULE__{} = context), do: context

  def new(attrs) do
    struct(__MODULE__, attrs)
  end

  @doc """
  A context for work the application does on its own behalf (a job, a
  projection, a lookup during sign-in): the system actor, acting in `tenant`
  (a `%TenantContext{}` or `%GlobalContext{}`). `attrs` adds other fields,
  such as `assigns`.
  """
  def system(tenant, attrs \\ []) do
    new([auth_context: AuthContext.new(actor: SystemActor.new()), tenant: tenant] ++ attrs)
  end

  @doc """
  `context` for a call that reads only `fields` (see `Dobro.App.Selection.new/1`):
  the next route called with it narrows its read to them, as it would to a
  GraphQL request's fields.

  A route reads whole results when called from inside another, so narrowing
  is the caller's choice, for reads that are heavy unless narrowed (a list, a
  record with preloads). The caller must select every field it then uses:

      list_items_api().get_list_item(%{id: id}, ExecutionContext.selecting(context, [:kind, :name]))
  """
  @spec selecting(t(), [atom() | {atom(), list()}]) :: t()
  def selecting(%__MODULE__{} = context, fields) when is_list(fields) do
    %{context | selection: Selection.new(fields)}
  end

  @doc """
  `context` for work done on behalf of `cause`: an event (its `id` and its
  metadata's `correlation_id`) or a `MessageIdentity`. Every command run
  with the context then carries the cause's correlation and names the cause
  as its causation, so what a handler or a job records follows from the
  event it reacted to in the event history. A job carries the event's id
  and correlation id in its arguments and rebuilds the cause from them.

      ExecutionContext.system(tenant) |> ExecutionContext.caused_by(event)

  A cause that carries no correlation (an integration event published before
  it had one, or by another system) starts one, named by its own id. A cause
  with no id is none.
  """
  @spec caused_by(t(), MessageIdentity.t() | struct() | map() | nil) :: t()
  def caused_by(%__MODULE__{} = context, %MessageIdentity{id: id} = cause) when is_binary(id),
    do: %{context | causation: %{cause | correlation_id: cause.correlation_id || id}}

  def caused_by(%__MODULE__{} = context, %{id: id, metadata: %{} = metadata})
      when is_binary(id) do
    caused_by(
      context,
      MessageIdentity.new!(%{
        id: id,
        correlation_id: Map.get(metadata, :correlation_id),
        causation_id: Map.get(metadata, :causation_id)
      })
    )
  end

  def caused_by(%__MODULE__{} = context, %{id: id} = cause) when is_binary(id) do
    caused_by(
      context,
      MessageIdentity.new!(%{
        id: id,
        correlation_id: Map.get(cause, :correlation_id),
        causation_id: Map.get(cause, :causation_id)
      })
    )
  end

  def caused_by(%__MODULE__{} = context, _no_cause), do: context

  @doc """
  The context a handler reacts to a domain `event` with: the system actor in
  the event's tenant (`metadata.tenant_id`; the global context when nil),
  caused by the event (`caused_by/2`).
  """
  @spec reacting_to(struct() | map()) :: t()
  def reacting_to(%{metadata: %{tenant_id: tenant_id}} = event) do
    tenant_id
    |> case do
      nil -> GlobalContext.new()
      id -> TenantContext.new(id: id)
    end
    |> system()
    |> caused_by(event)
  end

  @doc "The id of the context's tenant, or nil when it acts globally."
  def tenant_id(%__MODULE__{tenant: %TenantContext{id: id}}), do: id
  def tenant_id(_context), do: nil

  def fetch(struct, key) do
    Map.fetch(Map.from_struct(struct), key)
  end
end
