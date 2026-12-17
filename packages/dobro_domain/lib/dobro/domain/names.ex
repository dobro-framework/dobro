defmodule Dobro.Domain.Names do
  @moduledoc """
  The stored names of aggregates and events, and the modules behind them.

  A name is stored for the life of the data: an aggregate's stream name heads
  every stream it has (`stream_name` in the outbox and the event store, the
  cursor a handler keeps on it), and an event's name is the `event_type` of
  every stored copy of it. So a name is declared, apart from the module that
  happens to implement it today:

      use Dobro.Domain.Aggregate, stream: "funeral_planning.case"

      use Dobro.Domain.EventDefinition, namespace: "funeral_planning"
      defevent CaseCreated                         # "funeral_planning.case_created"
      defevent CaseCreated, name: "funeral_planning.case_opened"

  Undeclared, a name is the module's, as `inspect/1` spells it (the stream's
  with `_events`): unique by construction, and what a move or rename of the
  module changes. An application declares its names, so that its history
  survives the module.

  This module finds the module a stored name belongs to, for decoding an
  event and replaying a stream: an index over the modules that export
  `__event_name__/0`, or `__stream_name__/0` beside `__identity_fields__/0`
  (so a handler's `__stream_name__/0` does not count). The index is built on
  first use from the loaded modules and the modules of every application
  that depends on `dobro_domain`, and rebuilt on a miss, so a module loaded
  later is found. Two modules declaring one name is an error, raised when
  the index is built.
  """

  @key {__MODULE__, :index}

  @doc "The module of the event stored under `name`."
  @spec event_module(String.t()) :: {:ok, module()} | :error
  def event_module(name) when is_binary(name), do: lookup(:events, name)

  @doc "The aggregate whose streams `stream_name` heads (the stream's first segment)."
  @spec aggregate_module(String.t()) :: {:ok, module()} | :error
  def aggregate_module(stream_name) when is_binary(stream_name),
    do: lookup(:aggregates, stream_name)

  @doc """
  Every declared name beside the module-derived name it replaces, for a
  migration that respells stored rows (`Dobro.Ecto.Migrations.Events` version
  5, `Dobro.Ecto.Migrations.EventStore` version 3).
  """
  @spec renames() :: %{streams: %{String.t() => String.t()}, events: %{String.t() => String.t()}}
  def renames do
    index = rebuild()

    %{
      streams: declared(index.aggregates, &default_stream_name/1),
      events: declared(index.events, &default_event_name/1)
    }
  end

  # Each name that differs from the module-derived one, keyed by that one.
  defp declared(names, default) do
    for {name, mod} <- names, name != default.(mod), into: %{}, do: {default.(mod), name}
  end

  @doc "A stream name no declaration replaced: the module's, with `_events`."
  def default_stream_name(module), do: "#{inspect(module)}_events"

  @doc "An event name no declaration replaced: the module's."
  def default_event_name(module), do: inspect(module)

  @doc false
  # The name `defevent` gives an event: declared, under its module's
  # namespace (`case_created` from `CaseCreated`), or the module's.
  def event_name(module, nil, nil), do: default_event_name(module)

  def event_name(module, nil, namespace) when is_binary(namespace),
    do: "#{namespace}.#{module |> Module.split() |> List.last() |> Macro.underscore()}"

  def event_name(_module, name, _namespace) when is_binary(name), do: name

  @doc "Forgets the index; the next lookup builds it again."
  def reset, do: :persistent_term.erase(@key)

  defp lookup(kind, name) do
    with :error <- Map.fetch(Map.fetch!(index(), kind), name) do
      Map.fetch(Map.fetch!(rebuild(), kind), name)
    end
  end

  defp index do
    case :persistent_term.get(@key, nil) do
      nil -> rebuild()
      index -> index
    end
  end

  defp rebuild do
    index = build()
    :persistent_term.put(@key, index)
    index
  end

  defp build do
    candidates()
    |> Enum.reduce(%{events: %{}, aggregates: %{}}, fn mod, index ->
      cond do
        function_exported?(mod, :__event_name__, 0) ->
          put_name(index, :events, mod.__event_name__(), mod)

        function_exported?(mod, :__stream_name__, 0) and
            function_exported?(mod, :__identity_fields__, 0) ->
          put_name(index, :aggregates, mod.__stream_name__(), mod)

        true ->
          index
      end
    end)
  end

  defp put_name(index, kind, name, mod) do
    case Map.fetch(index[kind], name) do
      {:ok, ^mod} ->
        index

      {:ok, other} ->
        raise ArgumentError,
              "#{inspect(mod)} and #{inspect(other)} both declare the " <>
                "#{if kind == :events, do: "event", else: "stream"} name #{inspect(name)}"

      :error ->
        put_in(index, [kind, name], mod)
    end
  end

  # Modules already loaded (test modules among them), and every module of an
  # application built on dobro_domain, loaded so its exports can be read.
  defp candidates do
    loaded = for {mod, _file} <- :code.all_loaded(), do: mod

    declared =
      for {app, _, _} <- Application.loaded_applications(),
          :dobro_domain in (Application.spec(app, :applications) || []),
          mod <- Application.spec(app, :modules) || [],
          Code.ensure_loaded?(mod),
          do: mod

    Enum.uniq(loaded ++ declared)
  end
end
