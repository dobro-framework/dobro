defmodule Dobro.App.ExecutionContext do
  @moduledoc """
  ExecutionContext holds context information for executing use cases
  """

  use TypedStruct

  alias Dobro.App.Auth.{AuthContext, GlobalContext, SystemActor, TenantContext}
  alias Dobro.App.Selection

  typedstruct do
    field :auth_context, AuthContext.t(), default: nil
    field :tenant, TenantContext.t() | GlobalContext.t(), default: nil
    field :selection, Selection.t(), default: nil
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

  @doc "The id of the context's tenant, or nil when it acts globally."
  def tenant_id(%__MODULE__{tenant: %TenantContext{id: id}}), do: id
  def tenant_id(_context), do: nil

  def fetch(struct, key) do
    Map.fetch(Map.from_struct(struct), key)
  end
end
