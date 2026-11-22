defmodule Dobro.Infra.Data.RepoContext do
  @moduledoc """
  Builds read and write repository contexts from tenant scope.
  """

  alias Dobro.App.Auth.{GlobalContext, TenantContext}
  alias Dobro.Infra.Data.ReadRepo
  alias Dobro.Infra.Data.WriteRepo

  # A nil tenant is not global: callers pass `%GlobalContext{}` for that.
  @spec for_tenant(TenantContext.t() | GlobalContext.t(), :read | :write) :: map()
  def for_tenant(%TenantContext{} = tenant, :read), do: ReadRepo.Context.new(tenant: tenant)
  def for_tenant(%TenantContext{} = tenant, :write), do: WriteRepo.Context.new(tenant: tenant)
  def for_tenant(%GlobalContext{} = tenant, :read), do: ReadRepo.Context.new(tenant: tenant)
  def for_tenant(%GlobalContext{} = tenant, :write), do: WriteRepo.Context.new(tenant: tenant)

  def for_tenant(nil, _mode) do
    raise ArgumentError,
          "a repo context needs a tenant or %GlobalContext{}; nil is not global"
  end
end
