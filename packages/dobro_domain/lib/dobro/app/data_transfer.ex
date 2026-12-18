defmodule Dobro.App.DataTransfer do
  @moduledoc """
  Provides a DTO protocol to convert structs to DTOs, and a Journal protocol
  for the form the event store keeps.
  """
  defprotocol DTO do
    @fallback_to_any true
    @spec to_dto(term()) :: term()
    def to_dto(data)
  end

  defimpl DTO, for: Any do
    def to_dto(%_{} = struct) do
      struct
      |> Map.from_struct()
      |> Map.delete(:__meta__)
      |> Enum.into(%{}, fn {k, v} -> {k, DTO.to_dto(v)} end)
    end

    def to_dto(list) when is_list(list),
      do: Enum.map(list, &DTO.to_dto/1)

    def to_dto(map) when is_map(map) do
      Enum.into(map, %{}, fn {k, v} -> {k, DTO.to_dto(v)} end)
    end

    def to_dto(other), do: other
  end

  defprotocol Journal do
    @moduledoc """
    How a value is kept in the event store.

    Everything is journaled as its DTO unless its type says otherwise: the
    fallback walks structs, lists and maps as `DTO` does, so a value that
    implements this protocol answers for itself at any depth. `Dobro.Domain.Secret`
    is journaled as nil; the outbox, a row and a handler still get its `DTO`.
    """
    @fallback_to_any true
    @spec to_journal(term()) :: term()
    def to_journal(data)
  end

  defimpl Journal, for: Any do
    def to_journal(%_{} = struct) do
      # A type with its own DTO (a date, an amount, a single-value value
      # object) is journaled as that; only a plain struct is walked.
      if DTO.impl_for(struct) == DTO.Any do
        struct
        |> Map.from_struct()
        |> Map.delete(:__meta__)
        |> Enum.into(%{}, fn {k, v} -> {k, Journal.to_journal(v)} end)
      else
        DTO.to_dto(struct)
      end
    end

    def to_journal(list) when is_list(list), do: Enum.map(list, &Journal.to_journal/1)

    def to_journal(map) when is_map(map) do
      Enum.into(map, %{}, fn {k, v} -> {k, Journal.to_journal(v)} end)
    end

    def to_journal(other), do: other
  end

  defimpl DTO, for: Date do
    # Keep calendar dates intact. The Any impl would Map.from_struct/1 them into
    # %{year:, month:, day:, calendar:}, which Types.Date.new/1 rejects as nil.
    def to_dto(%Date{} = value), do: value
  end

  defimpl DTO, for: Decimal do
    # Keep amounts exact: the Any impl would flatten them into
    # %{coef:, exp:, sign:}, which Types.Decimal.new/1 rejects as nil.
    def to_dto(%Decimal{} = value), do: value
  end

  defimpl DTO, for: Time do
    def to_dto(%Time{} = value), do: value
  end

  defimpl DTO, for: NaiveDateTime do
    def to_dto(%NaiveDateTime{} = value) do
      DateTime.from_naive!(value, "Etc/UTC")
    end
  end

  defimpl DTO, for: DateTime do
    def to_dto(%DateTime{} = value), do: value
  end
end
