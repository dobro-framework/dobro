defmodule Dobro.Infra.Data.Mapper do
  @moduledoc """
  Maps domain entities to their data layer representations and vice versa.

  This module provides utilities for mapping between different data structures,
  typically used for converting between domain models, data transfer objects (DTOs),
  and database entities within the infrastructure layer.

  ## Usage

  This module should be used when you need to transform data across different
  layers of the application while maintaining separation of concerns.
  """
  defmacro __using__(_opts \\ []) do
    quote do
      import Dobro.Schema.DomainValue
      alias Dobro.App.DataTransfer.DTO
      alias Dobro.Schema.{ListOf, NonNull, OneOf, OneOfBy}

      @doc """
      Converts a data transfer object (DTO) to a domain aggregate.
      """
      def to_domain(%{} = dto, aggregate_module) when is_struct(dto) do
        dto
        |> Map.from_struct()
        |> to_domain(aggregate_module)
      end

      def to_domain(%{} = dto, aggregate_module) do
        initial = %{version: dto.version}

        fields =
          aggregate_module.__schema__()
          |> Enum.reduce_while({:ok, initial}, fn {key, {type, _opts}}, {:ok, acc} ->
            parent = Map.merge(dto, acc)

            with {:ok, value} <- apply(__MODULE__, :get_from_dto, [dto, key]),
                 value <- load!(value, type, parent),
                 {:ok, acc} <- apply(__MODULE__, :put_in_domain, [acc, key, value]) do
              {:cont, {:ok, acc}}
            else
              {:error, error} ->
                {:halt, {:error, error}}
            end
          end)

        case fields do
          {:ok, fields} ->
            {:ok, struct(aggregate_module, fields)}

          {:error, error} ->
            {:error, error}
        end
      end

      @doc """
      Gets a value from a data transfer object (DTO) by key.
      """
      @spec get_from_dto(term(), atom()) :: {:ok, term()} | {:error, term()}
      def get_from_dto(dto, key) do
        {:ok, Map.get(dto, key)}
      end

      @spec put_in_dto(map(), atom(), term()) :: {:ok, map()} | {:error, term()}
      def put_in_dto(dto, key, value) do
        {:ok, dto |> Map.put(key, value)}
      end

      @spec put_in_domain(map(), atom(), term()) :: {:ok, map()} | {:error, term()}
      def put_in_domain(domain, key, value) do
        {:ok, domain |> Map.put(key, value)}
      end

      @spec get_from_domain(term(), atom()) :: {:ok, term()} | {:error, term()}
      def get_from_domain(domain, key) do
        {:ok, Map.get(domain, key)}
      end

      defp dto_for(value, type), do: {:ok, dump_for_type(value, type)}

      defp dump_for_type(nil, _type), do: nil

      defp dump_for_type(value, %ListOf{of_type: of_type}) when is_list(value) do
        Enum.map(value, &dump_for_type(&1, of_type))
      end

      defp dump_for_type(value, %NonNull{of_type: of_type}) do
        dump_for_type(value, of_type)
      end

      defp dump_for_type(value, type) when is_atom(type) do
        cond do
          Dobro.Enum.enum?(type) ->
            type.dump(value)

          (OneOf.one_of?(type) or OneOfBy.one_of_by?(type)) and function_exported?(type, :dump, 1) ->
            type.dump(value)

          function_exported?(type, :dump, 1) and is_struct(value, type) ->
            type.dump(value)

          true ->
            dump_struct_or_dto(value)
        end
      end

      defp dump_for_type(value, _type), do: dump_struct_or_dto(value)

      defp dump_struct_or_dto(%{__struct__: mod} = value) do
        if function_exported?(mod, :dump, 1) do
          mod.dump(value)
        else
          DTO.to_dto(value)
        end
      end

      defp dump_struct_or_dto(value), do: DTO.to_dto(value)

      @doc """
      Converts an aggregate to an Ecto changeset using the provided schema
      module, refused when the schema's validation fails.
      """
      def to_changeset(aggregate, schema) do
        aggregate
        |> changeset_from_domain(schema)
        |> checked_changeset()
      end

      @doc """
      The aggregate's fields cast by the schema's `changeset/2`, with its
      validation errors kept for `checked_changeset/1`, so a write repo can set
      a field the aggregate does not hold (the owner) before it is checked.
      """
      def changeset_from_domain(aggregate, schema) do
        initial = %{version: aggregate.version || 0}

        fields =
          aggregate.__struct__.__schema__()
          |> Enum.reduce_while({:ok, initial}, fn {key, {type, _opts}}, {:ok, acc} ->
            with {:ok, value} <- apply(__MODULE__, :get_from_domain, [aggregate, key]),
                 {:ok, value} <- dto_for(value, type),
                 {:ok, acc} <- apply(__MODULE__, :put_in_dto, [acc, key, value]) do
              {:cont, {:ok, acc}}
            else
              {:error, error} ->
                {:halt, {:error, error}}
            end
          end)

        case fields do
          {:ok, fields} ->
            schema.__struct__.changeset(schema, fields)

          {:error, error} ->
            raise "Could not build changeset: #{error}"
        end
      end

      @doc "The changeset, or the fields its validation refused."
      def checked_changeset(%Ecto.Changeset{errors: []} = changeset), do: {:ok, changeset}

      def checked_changeset(%Ecto.Changeset{} = changeset),
        do: {:error, errors_from_changeset(changeset)}

      defp errors_from_changeset(%{errors: errors}) do
        Dobro.Error.new(
          :changeset_errors,
          description: "Changeset error fields: #{Enum.join(Keyword.keys(errors), ", ")}"
        )
      end

      defoverridable(
        to_domain: 2,
        to_changeset: 2,
        changeset_from_domain: 2,
        get_from_dto: 2,
        put_in_dto: 3,
        get_from_domain: 2,
        put_in_domain: 3
      )
    end
  end
end
