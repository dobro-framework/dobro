defmodule Dobro.Domain.EventDefinition do
  @moduledoc """
  Macros for defining versioned domain events.

  ## Example

      defmodule MyApp.OrderEvents do
        use Dobro.Domain.EventDefinition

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

  ## Names

  An event is stored under a name (`event_type`) for the life of the data, so
  the name is declared apart from the module (`Dobro.Domain.Names`):
  `namespace:` on `use` names every event of the module
  `"<namespace>.<event in snake_case>"` (`OrderPlaced` under `"orders"` is
  `"orders.order_placed"`), and `name:` on one `defevent` names it exactly.
  Undeclared, an event's name is its module's.
  """

  @doc """
  Macro for defining an event definition.

  Options: `namespace:`, the prefix of every event's name in this module.
  """
  defmacro __using__(opts \\ []) do
    namespace = Keyword.get(opts, :namespace)

    unless is_nil(namespace) or (is_binary(namespace) and namespace != "") do
      raise ArgumentError,
            "Dobro.Domain.EventDefinition namespace: must be a name such as \"orders\", got: #{inspect(namespace)}"
    end

    quote do
      import Dobro.Domain.EventDefinition, only: [defevent: 2, defevent: 3]
      use Dobro.Contract
      @dobro_event_namespace unquote(namespace)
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
      dobro_event_namespace = Module.get_attribute(__MODULE__, :dobro_event_namespace)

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

        @event_name Dobro.Domain.Names.event_name(
                      __MODULE__,
                      unquote(name),
                      dobro_event_namespace
                    )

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
