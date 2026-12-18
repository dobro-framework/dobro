defmodule Dobro.App.ExecutionContextTest do
  use ExUnit.Case, async: true

  alias Dobro.App.Auth.{AuthContext, GlobalContext, SystemActor, TenantContext}
  alias Dobro.App.ExecutionContext
  alias Dobro.Domain.Messages.MessageIdentity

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

  describe "caused_by/2" do
    test "an event names the cause: its id, and its metadata's correlation" do
      event = %{
        id: "evt-1",
        metadata: %{correlation_id: "corr-1", causation_id: "cmd-0", tenant_id: 4}
      }

      assert %ExecutionContext{
               causation: %MessageIdentity{
                 id: "evt-1",
                 correlation_id: "corr-1",
                 causation_id: "cmd-0"
               }
             } =
               ExecutionContext.system(TenantContext.new(id: 4))
               |> ExecutionContext.caused_by(event)
    end

    test "an integration event names the cause by its id and correlation; without one it starts one" do
      context = ExecutionContext.system(TenantContext.new(id: 4))

      assert %{causation: %MessageIdentity{id: "int-1", correlation_id: "corr-1"}} =
               ExecutionContext.caused_by(context, %{id: "int-1", correlation_id: "corr-1"})

      assert %{causation: %MessageIdentity{id: "int-1", correlation_id: "int-1"}} =
               ExecutionContext.caused_by(context, %{id: "int-1", correlation_id: nil})

      assert ExecutionContext.caused_by(context, %{routing_key: "a.b"}) == context
    end

    test "reacting_to/1 is the system in the event's tenant, or global, caused by it" do
      event = %{id: "evt-1", metadata: %{correlation_id: "corr-1", tenant_id: 4}}

      assert %ExecutionContext{
               auth_context: %AuthContext{actor: %SystemActor{}},
               tenant: %TenantContext{id: 4},
               causation: %MessageIdentity{id: "evt-1", correlation_id: "corr-1"}
             } = ExecutionContext.reacting_to(event)

      assert %ExecutionContext{tenant: %GlobalContext{}} =
               ExecutionContext.reacting_to(%{
                 event
                 | metadata: %{correlation_id: "c", tenant_id: nil}
               })
    end

    test "a message identity is the cause as given, and nil leaves the context alone" do
      cause = MessageIdentity.new!(%{id: "evt-1", correlation_id: "corr-1"})
      context = ExecutionContext.system(TenantContext.new(id: 4))

      assert %ExecutionContext{causation: ^cause} = ExecutionContext.caused_by(context, cause)
      assert ExecutionContext.caused_by(context, nil) == context
    end
  end
end
