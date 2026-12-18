defmodule Dobro.App.DomainEventCodec do
  @moduledoc """
  Encodes and decodes domain event structs for storage and outbox relay.

  Encode deep-flattens nested structs via `Dobro.App.DataTransfer.DTO` so
  payloads are always JSON-safe maps.

  `event_type` is the event's stored name (`Dobro.Domain.Names`): what
  `defevent` declared, or the module's name for an ad-hoc event struct, which
  decode finds through the names index or, failing that, spells into the
  module.

  Decode rehydrates nested value objects when the event module defines a
  payload schema (`defevent` / `payload do`); otherwise atomizes keys into a
  plain map (legacy / ad-hoc event structs).
  """

  alias Dobro.App.DataTransfer.DTO
  alias Dobro.App.DataTransfer.Journal
  alias Dobro.Domain.Messages.Actor
  alias Dobro.Domain.Messages.EventMetadata
  alias Dobro.Domain.Names
  alias Dobro.Pipeline
  alias Dobro.State

  @doc """
  Encodes a domain event struct to a JSON-friendly map: `event_type`, `id`,
  `version`, `metadata` and `payload`.
  """
  @spec encode(struct()) :: map()
  def encode(%{__struct__: module} = event) do
    %{
      "event_type" => event_type(module),
      "id" => Map.get(event, :id),
      "version" => Map.get(event, :version),
      "metadata" => DTO.to_dto(Map.get(event, :metadata)),
      "payload" => DTO.to_dto(Map.get(event, :payload))
    }
  end

  @doc """
  Encodes a domain event as the event store keeps it: `encode/1` with the
  payload in its journal form (`Dobro.App.DataTransfer.Journal`), so a
  `Dobro.Domain.Secret` anywhere in it is stored as nil.
  """
  @spec encode_for_journal(struct()) :: map()
  def encode_for_journal(event) do
    %{encode(event) | "payload" => Journal.to_journal(Map.get(event, :payload))}
  end

  @doc """
  Whether the event store keeps the event's payload whole: false when its
  journal form leaves out something the event carries (a secret with a
  value), which a replay could then never restore.
  """
  @spec journaled_whole?(struct()) :: boolean()
  def journaled_whole?(event) do
    payload = Map.get(event, :payload)
    Journal.to_journal(payload) == DTO.to_dto(payload)
  end

  @doc """
  Decodes a stored event map back to a domain event struct.

  A row written without `metadata` decodes with it nil.
  """
  @spec decode(map()) :: struct()
  def decode(%{"event_type" => event_type} = data) do
    module = event_module(event_type)

    struct(module, %{
      id: data["id"],
      version: data["version"],
      metadata: decode_metadata(data["metadata"]),
      payload: decode_payload(module, data["payload"])
    })
  end

  defp event_type(module) do
    if function_exported?(module, :__event_name__, 0),
      do: module.__event_name__(),
      else: inspect(module)
  end

  defp event_module(event_type) do
    case Names.event_module(event_type) do
      {:ok, module} ->
        module

      :error ->
        # An ad-hoc event struct, stored under its module's name.
        module = event_type |> String.split(".") |> Module.safe_concat()
        Code.ensure_loaded!(module)
        module
    end
  end

  defp decode_payload(event_module, raw) do
    input = atomize_keys(raw || %{})

    case payload_schema(event_module) do
      nil -> input
      payload_mod -> hydrate_payload(payload_mod, input)
    end
  end

  defp payload_schema(event_module) do
    with true <- function_exported?(event_module, :__schema__, 1),
         {payload_mod, _opts} when is_atom(payload_mod) <- event_module.__schema__(:payload),
         true <- Code.ensure_loaded?(payload_mod),
         true <- function_exported?(payload_mod, :__schema__, 0) do
      payload_mod
    else
      _ -> nil
    end
  end

  defp hydrate_payload(payload_mod, input) do
    pipeline =
      Pipeline.new(
        state: %{value: %{}},
        input: input,
        config: %{schema_module: payload_mod}
      )
      |> State.hydrate_all()

    case pipeline do
      %{errors: []} ->
        struct(payload_mod, pipeline.state.value)

      %{errors: errors} ->
        raise ArgumentError,
              "failed to hydrate event payload #{inspect(payload_mod)}: #{inspect(errors)}"
    end
  end

  defp decode_metadata(nil), do: nil

  defp decode_metadata(data) when is_map(data) do
    # Input normalisation atomizes known fields safely (a cold VM may not have
    # :correlation_id etc. in the atom table until the contracts load).
    Code.ensure_loaded!(EventMetadata)
    Code.ensure_loaded!(Actor)
    EventMetadata.new!(data)
  end

  defp atomize_keys(map) when is_map(map) do
    Map.new(map, fn
      {key, value} when is_binary(key) -> {atomize_key(key), atomize_keys(value)}
      {key, value} when is_atom(key) -> {key, atomize_keys(value)}
    end)
  end

  defp atomize_keys(list) when is_list(list), do: Enum.map(list, &atomize_keys/1)
  defp atomize_keys(value), do: value

  defp atomize_key(key) when is_binary(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> key
  end
end
