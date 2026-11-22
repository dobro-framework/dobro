defmodule Dobro.App.ExecutionContext do
  @moduledoc """
  ExecutionContext holds context information for executing use cases
  """

  use TypedStruct

  alias Dobro.App.Auth.{AuthContext, GlobalContext, TenantContext}
  alias Dobro.App.Selection

  typedstruct do
    field(:auth_context, AuthContext.t(), default: nil)
    field(:tenant, TenantContext.t() | GlobalContext.t(), default: nil)
    field(:selection, Selection.t(), default: nil)
    # Values the host application carries with a call (e.g. the client's IP,
    # or a switch its own middleware reads). Dobro never reads them.
    field(:assigns, map(), default: %{})
  end

  def new(%__MODULE__{} = context), do: context

  def new(attrs) do
    struct(__MODULE__, attrs)
  end

  def fetch(struct, key) do
    Map.fetch(Map.from_struct(struct), key)
  end
end
