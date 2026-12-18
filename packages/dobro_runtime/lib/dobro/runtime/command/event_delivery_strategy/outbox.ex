defmodule Dobro.Runtime.Command.EventDeliveryStrategy.Outbox do
  @moduledoc """
  Stages a command's domain events in the configured domain outbox
  (`config :dobro_runtime, :domain_events, outbox: ...`), in the command's
  transaction when the outbox is transactional.

  Each row carries its stream (the aggregate type) and a partition key (the
  aggregate instance: `stream/tenant/identity`).
  """

  @behaviour Dobro.App.Command.EventDeliveryStrategy

  alias Dobro.App.Auth.{GlobalContext, TenantContext}
  alias Dobro.Runtime.Outbox

  @impl true
  def stage([], _context, _opts), do: :ok

  def stage(events, %{aggregate: aggregate} = context, _opts) do
    module = aggregate_module(aggregate)

    Outbox.stage(:domain, events, %{
      stream_name: module.__stream_name__(),
      partition_key: partition_key(module, aggregate, Map.get(context, :tenant))
    })
  end

  @impl true
  def deliver(_events, _context, _opts), do: :ok

  @impl true
  def transactional_stage?, do: Outbox.transactional?(:domain)

  defp aggregate_module(%module{}), do: module
  defp aggregate_module(module) when is_atom(module), do: module

  @doc false
  def partition_key(module, aggregate, tenant) do
    Enum.join(
      [module.__stream_name__(), tenant_part(tenant), identity_part(module, aggregate)],
      "/"
    )
  end

  defp tenant_part(%GlobalContext{}), do: "global"
  defp tenant_part(%TenantContext{id: id}) when not is_nil(id), do: "tenant:#{id}"

  defp tenant_part(%TenantContext{identifier: identifier}) when is_binary(identifier),
    do: "identifier:#{identifier}"

  defp tenant_part(_), do: "none"

  defp identity_part(module, %{} = aggregate) when is_struct(aggregate) do
    fields =
      if function_exported?(module, :__identity_fields__, 0),
        do: module.__identity_fields__(),
        else: [:id]

    aggregate
    |> Map.take(fields)
    |> Enum.sort()
    |> Enum.map_join(":", fn {key, value} -> "#{key}:#{value}" end)
    |> case do
      "" -> "none"
      identity -> identity
    end
  end

  defp identity_part(_module, _aggregate), do: "none"
end
