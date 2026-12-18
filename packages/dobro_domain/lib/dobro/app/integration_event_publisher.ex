defmodule Dobro.App.IntegrationEventPublisher do
  @moduledoc """
  Domain event handler that publishes integration events.

  One module covers a bounded context. `topic` and `subject_type` on `use`
  are BC defaults. Each `publish` clause sets `stream_name`, `subject_id`,
  and optionally overrides `topic`, `subject_type`, or `name`. A clause with
  no `transform` re-casts the domain payload. `transform` receives the domain
  payload and returns the public map.

  `subject_id:` names the payload field holding the subject's id, or a path
  into a field holding a value (`subject_id: [:subject, :id]`); so does
  `subject_type: {:field, …}`. The envelope's subject stays flat.

  Event names default to the underscored last segment of the event module
  (`CaseStatusTransitioned` → `case_status_transitioned`). The routing key is
  `topic.event_name` (for example `funeral_planning.case_status_transitioned`).

  After the transform, atom values in the public map are stored as strings,
  including atoms nested in maps and lists. `true`, `false`, and `nil` stay
  booleans and null. Map keys are left as atoms; the outbox dump stringifies them.

  The generated handler keeps one subscription per source stream. It is
  registered with `integration: true`, so the catalog can find publishers
  without asking every domain handler.
  """

  alias Dobro.Integration.Pattern

  defmacro __using__(opts \\ []) do
    quote do
      use Dobro.Spec.Adapter, port: Dobro.Ports.EventHandler, for: [integration: true]
      import Dobro.App.IntegrationEventPublisher, only: [publish: 1, publish: 2]
      @before_compile Dobro.App.IntegrationEventPublisher
      Module.register_attribute(__MODULE__, :integration_clauses, accumulate: true)
      @integration_defaults unquote(opts)
      def __ack__, do: :with_work
    end
  end

  @doc """
  Publishes `event_module` when that domain event is delivered.

  Options: `:stream_name`, `:topic`, `:subject_type`, `:subject_id`, `:name`,
  `:transform`.
  """
  defmacro publish(event_module) do
    quote do
      publish(unquote(event_module), [])
    end
  end

  defmacro publish(event_module, opts) do
    transform = Keyword.get(opts, :transform)
    meta = Keyword.delete(opts, :transform)

    quote do
      @integration_clauses {unquote(event_module), unquote(Macro.escape(meta))}

      def handle(%unquote(event_module){} = event) do
        event
        |> unquote(__MODULE__).build(
          unquote(Macro.escape(meta)),
          @integration_defaults,
          unquote(transform)
        )
        |> Dobro.Integration.publish()
      end
    end
  end

  defmacro __before_compile__(env) do
    clauses = Module.get_attribute(env.module, :integration_clauses) || []
    defaults = Module.get_attribute(env.module, :integration_defaults) || []

    streams =
      Enum.map(clauses, fn {_event, meta} ->
        Keyword.get(meta, :stream_name) || Keyword.get(defaults, :stream_name)
      end)

    events =
      Enum.map(clauses, fn {event_module, meta} ->
        opts = Keyword.merge(defaults, meta)
        topic = Keyword.fetch!(opts, :topic)
        name = Keyword.get(opts, :name) || default_event_name(event_module)

        %{
          routing_key: Pattern.routing_key(topic, name),
          subject_type: Keyword.get(opts, :subject_type),
          stream_name: Keyword.get(opts, :stream_name),
          topic: topic,
          event_name: name
        }
      end)

    quote do
      def handle(_event), do: :ok

      def __stream_names__ do
        Enum.uniq(unquote(streams))
      end

      def __stream_name__ do
        case __stream_names__() do
          [stream | _] -> stream
          [] -> nil
        end
      end

      def __integration_events__, do: unquote(Macro.escape(events))
    end
  end

  @doc false
  def build(event, meta, defaults, transform) do
    opts = Keyword.merge(defaults, meta)

    payload =
      event.payload
      |> transform_payload(transform)
      |> put_context(Map.get(event, :metadata))
      |> encode_values()

    topic = Keyword.fetch!(opts, :topic)
    name = Keyword.get(opts, :name) || event_name(event)

    %{
      id: event.id,
      topic: topic,
      event_name: name,
      payload: payload,
      causation_id: event.id,
      correlation_id: correlation_id(event),
      partition_key: fetch_field(event.payload, Keyword.fetch!(opts, :subject_id)),
      subject_type: subject_type(opts, event.payload),
      subject_id: fetch_field(event.payload, Keyword.fetch!(opts, :subject_id)),
      occurred_at: occurred_at(event)
    }
  end

  # `subject_type: {:field, :subject_type}` (or a path, `{:field, [:subject, :type]}`)
  # reads the value from the domain payload.
  # A string is a fixed subject type for the whole stream.
  defp subject_type(opts, payload) do
    case Keyword.fetch!(opts, :subject_type) do
      {:field, field} -> fetch_field(payload, field)
      value -> value
    end
  end

  defp transform_payload(payload, nil) do
    payload
    |> Map.from_struct()
    |> Map.drop([:__struct__])
  end

  defp transform_payload(payload, transform) when is_function(transform, 1) do
    case transform.(payload) do
      map when is_map(map) -> map
    end
  end

  # The domain event's envelope travels with the integration event as plain
  # data: the tenant it happened in and the actor who caused it. Consumers
  # interpret the actor; the publisher does not.
  defp put_context(payload, %{} = metadata) when is_map(payload) do
    payload
    |> Map.put_new(:tenant_id, Map.get(metadata, :tenant_id))
    |> Map.put_new(:actor, actor_data(Map.get(metadata, :actor)))
  end

  defp put_context(payload, _), do: payload

  defp actor_data(%{} = actor),
    do: %{type: Map.get(actor, :type), id: Map.get(actor, :id), name: Map.get(actor, :name)}

  defp actor_data(_), do: nil

  defp correlation_id(%{metadata: %{correlation_id: id}}), do: id
  defp correlation_id(_event), do: nil

  defp occurred_at(%{metadata: %{occurred_at: %DateTime{} = at}}), do: at
  defp occurred_at(_), do: nil

  # Enum members are bare atoms. The bus stores them as strings.
  defp encode_values(map) when is_map(map) and not is_struct(map) do
    Map.new(map, fn {key, value} -> {key, encode_values(value)} end)
  end

  defp encode_values(list) when is_list(list) do
    Enum.map(list, &encode_values/1)
  end

  defp encode_values(value) when value in [nil, true, false], do: value
  defp encode_values(value) when is_atom(value), do: Atom.to_string(value)
  defp encode_values(value), do: value

  defp event_name(%{__struct__: module}), do: default_event_name(module)

  defp default_event_name(module) when is_atom(module) do
    module |> Module.split() |> List.last() |> Macro.underscore()
  end

  defp fetch_field(payload, field) when is_atom(field) do
    Map.get(payload, field)
  end

  # A path reads into a field that holds a value: `[:subject, :id]`.
  defp fetch_field(payload, path) when is_list(path) do
    Enum.reduce(path, payload, fn field, value -> value && Map.get(value, field) end)
  end
end
