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
  """

  @doc """
  Macro for defining an event definition
  """
  defmacro __using__(_opts \\ []) do
    quote do
      import Dobro.Domain.EventDefinition, only: [defevent: 2]
      use Dobro.Contract
    end
  end

  @doc """
  Macro for defining an event
  """
  defmacro defevent(module_name, do: block) do
    quote location: :keep do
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
