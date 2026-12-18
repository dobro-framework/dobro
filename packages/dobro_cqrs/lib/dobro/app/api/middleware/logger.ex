defmodule Dobro.App.Api.Middleware.Logger do
  @moduledoc """
  API Logger middleware.

  Logs one line per route call: the route, the actor, the tenant, the outcome
  and the duration. Arguments and results are never logged, because they carry
  passwords, tokens, API keys and personal data.
  """

  use Dobro.App.Api.Middleware

  require Logger

  alias Dobro.App.Auth.{AuthContext, GlobalContext, TenantContext}

  def call(pipeline_context, execution_context, next) do
    started = System.monotonic_time()
    result = next.()
    duration = System.convert_time_unit(System.monotonic_time() - started, :native, :millisecond)

    Logger.info(fn ->
      "#{pipeline_context.type} #{route(pipeline_context.name)}" <>
        " actor=#{actor(execution_context.auth_context)}" <>
        " tenant=#{tenant(execution_context.tenant)}" <>
        " outcome=#{outcome(result)} duration_ms=#{duration}"
    end)

    result
  end

  @doc false
  def route({module, name}), do: "#{inspect(module)}.#{name}"
  def route(name), do: inspect(name)

  @doc false
  def actor(%AuthContext{actor: %{type: type, id: id}}), do: "#{type}:#{id}"
  def actor(%AuthContext{actor: %{type: type}}), do: to_string(type)
  def actor(_), do: "none"

  @doc false
  def tenant(%TenantContext{id: id} = tenant) when not is_nil(id),
    do: TenantContext.partition_key(tenant)

  def tenant(%TenantContext{identifier: identifier}), do: "identifier:#{identifier}"
  def tenant(%GlobalContext{}), do: "global"
  def tenant(_), do: "none"

  @doc false
  def outcome({:error, errors}), do: "error(#{reasons(errors)})"
  def outcome(:error), do: "error"
  def outcome(_), do: "ok"

  defp reasons(errors) when is_list(errors), do: Enum.map_join(errors, ",", &reason/1)
  defp reasons(error), do: reason(error)

  defp reason(%Dobro.Error{reason: reason}), do: to_string(reason)
  defp reason(reason) when is_atom(reason), do: to_string(reason)
  defp reason(_), do: "unknown"
end
