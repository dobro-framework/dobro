defmodule Dobro.Tenant do
  @moduledoc """
  Tenant context normalization for multi-tenant runtime partitioning.

  Aggregate actors and event streams always key by immutable tenant `:id`.

  When a `Dobro.Tenant.Resolver` is configured, incomplete tenant contexts are
  enriched via `normalize/1`:

  - identifier only → resolve `:id`
  - id only → resolve `:identifier` (for schema-prefixed repos)
  - both present → no lookup
  """

  alias Dobro.App.Auth.{GlobalContext, TenantContext}
  alias Dobro.Error

  @doc """
  Ensures a tenant context has both `:id` and `:identifier` when a resolver is configured.

  `%GlobalContext{}` is returned unchanged. Complete contexts are returned as-is.
  Anything else, `nil` included, is a `:tenant_required` error: a missing
  tenant is not the global context.
  Incomplete contexts are enriched via the configured `Dobro.Tenant.Resolver`.
  """
  @spec normalize(term()) :: {:ok, TenantContext.t() | GlobalContext.t()} | {:error, term()}
  def normalize(%GlobalContext{} = tenant), do: {:ok, tenant}

  def normalize(%TenantContext{id: id, identifier: identifier} = tenant)
      when not is_nil(id) and is_binary(identifier) and identifier != "" do
    {:ok, tenant}
  end

  def normalize(%TenantContext{} = tenant) do
    case resolver() do
      nil ->
        case tenant do
          %TenantContext{id: id} when not is_nil(id) -> {:ok, tenant}
          _ -> {:error, Error.new(:tenant_id_required)}
        end

      module ->
        module.normalize(tenant) |> then(&ensure_id/1)
    end
  end

  def normalize(_not_a_context),
    do: {:error, Error.new(:tenant_required, description: "Tenant context is required")}

  @doc "Like `normalize/1`, but raises on failure."
  @spec normalize!(TenantContext.t() | nil) :: TenantContext.t() | nil
  def normalize!(tenant) do
    case normalize(tenant) do
      {:ok, normalized} ->
        normalized

      {:error, reason} ->
        raise ArgumentError, "Failed to normalize tenant: #{inspect(reason)}"
    end
  end

  @doc """
  Partition key for tenant-scoped runtime resources after normalization.

  Always keys by tenant `:id`. Returns `{:ok, key}` or `{:error, reason}`.
  """
  @spec partition_key(TenantContext.t() | GlobalContext.t() | nil) ::
          {:ok, String.t()} | {:error, term()}
  def partition_key(%GlobalContext{}), do: {:ok, "global"}

  def partition_key(tenant) do
    with {:ok, normalized} <- normalize(tenant) do
      {:ok, TenantContext.partition_key(normalized)}
    end
  end

  @doc "Like `partition_key/1`, but raises on normalization failure."
  @spec partition_key!(TenantContext.t() | GlobalContext.t() | nil) :: String.t()
  def partition_key!(%GlobalContext{}), do: "global"

  def partition_key!(tenant) do
    case normalize!(tenant) do
      %GlobalContext{} -> "global"
      normalized -> TenantContext.partition_key(normalized)
    end
  end

  defp ensure_id({:ok, %TenantContext{id: id} = tenant}) when not is_nil(id), do: {:ok, tenant}
  defp ensure_id({:ok, _}), do: {:error, Error.new(:tenant_id_required)}
  defp ensure_id({:error, _} = error), do: error

  defp resolver, do: Dobro.Config.tenant_resolver()
end
