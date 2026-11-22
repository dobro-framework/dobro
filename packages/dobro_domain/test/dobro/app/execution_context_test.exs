defmodule Dobro.App.ExecutionContextTest do
  use ExUnit.Case, async: true

  alias Dobro.App.Auth.{AuthContext, GlobalContext, SystemActor, TenantContext}
  alias Dobro.App.ExecutionContext

  test "system/2 acts as the system actor in the given tenant" do
    tenant = TenantContext.new(%{id: 4, identifier: "acme"})

    assert %ExecutionContext{
             auth_context: %AuthContext{actor: %SystemActor{}},
             tenant: ^tenant,
             assigns: %{bypass: true}
           } = ExecutionContext.system(tenant, assigns: %{bypass: true})
  end

  test "tenant_id/1 is the tenant's id, or nil when acting globally" do
    assert 4 =
             ExecutionContext.tenant_id(ExecutionContext.new(tenant: TenantContext.new(%{id: 4})))

    assert nil == ExecutionContext.tenant_id(ExecutionContext.new(tenant: GlobalContext.new()))
    assert nil == ExecutionContext.tenant_id(nil)
  end
end
