defmodule Dobro.Domain.EventDefinition do
  @moduledoc """
  Macros for defining versioned domain events.

  ## Example

      defmodule MyApp.OrderEvents do
        use Dobro.Domain.EventDefinition, namespace: "orders"

        defevent OrderPlaced do
          payload do
            field :order_id, :id
            field :total, :float
          end
        end
      end

  Every event has an `id` (generated when it is built), a `version` (its
  position in the aggregate's stream), its `payload` (the fact) and `metadata`
  (`Dobro.Domain.Messages.EventMetadata`: correlation, causation, tenant, actor
  and time, set when the command commits).
  See the [package README](readme.html) for the full event lifecycle.

  ## Secrets

  A payload field that must not be kept for the life of the data (a password
  hash, an invitation token) is a `Dobro.Domain.Secret`:

      defevent PasswordChanged do
        payload do
          field :id, :id
          field :encrypted_password, Secret
          field :password_changed_at, :datetime
        end
      end

  The event itself is whole: `defapply` and handlers read the secret, and the
  outbox carries it for its retention. The event store keeps it as nil, so the
  stream still says that the password changed and when. Such an event belongs
  to a stateful aggregate; an event-sourced one refuses it.

  ## Names

  An event is stored under a name (`event_type`) for the life of the data, so
  the name is declared apart from the module (`Dobro.Domain.Names`):
  `namespace:` on `use` is required and names every event of the module
  `"<namespace>.<event in snake_case>"` (`OrderPlaced` under `"orders"` is
  `"orders.order_placed"`), and `name:` on one `defevent` names it exactly,
  for an event renamed after its rows were written. Two events of one module
  with one name do not compile.
  """

  @doc """
  Macro for defining an event definition.

  Options: `namespace:` (required), the prefix of every event's name in this
  module.
  """
  defmacro __using__(opts \\ []) do
    namespace = Keyword.get(opts, :namespace)

    unless is_binary(namespace) and namespace != "" do
      raise ArgumentError,
            "Dobro.Domain.EventDefinition needs namespace: the prefix of every event's stored " <>
              "name in this module, such as \"orders\" (got: #{inspect(namespace)}). " <>
              "Names are stored for the life of the data, so they are declared, not taken from the module."
    end

    quote do
      import Dobro.Domain.EventDefinition, only: [defevent: 2, defevent: 3]
      use Dobro.Contract
      @dobro_event_namespace unquote(namespace)
      Module.register_attribute(__MODULE__, :dobro_event_names, accumulate: true)
    end
  end

  @doc """
  Macro for defining an event.

  Options: `name:`, the event's stored name, instead of the one its module
  and namespace give it.
  """
  defmacro defevent(module_name, do: block), do: define_event(module_name, nil, block)

  defmacro defevent(module_name, opts, do: block) when is_list(opts) do
    name = Keyword.get(opts, :name)

    unless is_nil(name) or (is_binary(name) and name != "") do
      raise ArgumentError,
            "defevent name: must be a name such as \"orders.order_placed\", got: #{inspect(name)}"
    end

    define_event(module_name, name, block)
  end

  defp define_event(module_name, name, block) do
    quote location: :keep do
      dobro_event_name =
        Dobro.Domain.Names.event_name(
          Module.concat(__MODULE__, unquote(module_name)),
          unquote(name),
          Module.get_attribute(__MODULE__, :dobro_event_namespace)
        )

      if dobro_event_name in Module.get_attribute(__MODULE__, :dobro_event_names) do
        raise ArgumentError,
              "#{inspect(__MODULE__)} already has an event named #{inspect(dobro_event_name)}"
      end

      @dobro_event_names dobro_event_name

      defmodule unquote(module_name) do
        use Dobro.Schema
        import Dobro.State
        alias Dobro.Pipeline
        import Dobro.Pipeline
        import Dobro.Domain.EventDefinition, only: [payload: 1]

        alias Dobro.Domain.Id
        alias Dobro.Domain.Messages.EventMetadata

        schema do
          field :id, :string, required: true
          field :version, :integer, required: false
          field :metadata, EventMetadata, required: false
          unquote(block)
        end

        @event_name dobro_event_name

        @doc "The name this event is stored under (`Dobro.Domain.Names`)."
        def __event_name__, do: @event_name

        @doc """
        Creates a new event from its payload, generating its id unless one is given.

        `metadata` is not taken here: the commit sets it.
        """
        def new(%{payload: payload} = input) do
          input = %{payload: payload, id: Map.get(input, :id) || Id.generate()}

          Pipeline.new(
            state: %{value: Map.from_struct(%__MODULE__{})},
            input: input,
            config: %{schema_module: __MODULE__}
          )
          |> assign_all()
          |> cast()
        end

        @doc """
        Casts the event pipeline to an event struct
        """
        def cast(%Dobro.Pipeline{} = pipeline) do
          pipeline
          |> validate(__schema__())
          |> bind(fn pipeline ->
            put_in(pipeline.state, %{
              pipeline.state
              | value: struct(__MODULE__, pipeline.state.value)
            })
          end)
          |> finalize(:value)
        end
      end
    end
  end

  @doc """
  Macro for defining an event payload.

  Accepts the same options as `defcontract`, including `extends:`.
  """
  defmacro payload(opts \\ [], do: block) do
    quote do
      defcontract Payload, unquote(opts) do
        unquote(block)
      end

      field :payload, Payload, required: true
    end
  end
end
