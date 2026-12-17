defmodule Dobro.App.Command do
  @moduledoc """
  Command macro.

  A command names what it does to its aggregate through the handler
  (`handle Cmd, :fun`); whether the aggregate must exist is the aggregate's
  to say, by the arities it defines for `fun`: `fun/1` creates when there is
  none, `fun/2` updates one that exists. A create-only function (no `/2`) on
  an identity that already has an aggregate is refused with `already_exists`;
  an update-only function (no `/1`) with none is `not_found`.
  """

  alias Dobro.App.Command.Helpers

  defmacro __using__(_opts) do
    quote location: :keep do
      import Dobro.App.Command

      Module.register_attribute(__MODULE__, :payload_module, accumulate: false)

      defstruct payload: %{},
                identity: %{},
                create_identity: nil,
                message_identity: nil

      def new(%{} = args), do: Helpers.new(__MODULE__, args)
    end
  end

  defmacro identity(do: block) do
    quote do
      defmodule Identity do
        @moduledoc "Identity fields used to locate the aggregate targeted by this command."
        use Dobro.App.Schema,
          defaults: [required: true]

        schema(do: unquote(block))
      end

      def __identity__, do: Identity
    end
  end

  @doc """
  An identity of one field: `identity :subject, RecordRef` is
  `identity do field :subject, RecordRef end`.
  """
  defmacro identity(name, type, opts \\ []) do
    field = {:field, [], [name, type, opts]}
    quote do: identity(do: unquote(field))
  end

  @doc """
  The identity a create gives the new aggregate, when the command locates its
  aggregate by a natural key (`identity`) rather than by that identity.

      defcommand EnsureTask do
        identity do
          field :subject_type, :string
          field :subject_id, :string
          field :identifier, :string
        end

        create_identity do
          field :id, :uuid, generate: {Dobro.Domain.Id, :generate}
        end
      end

  It is cast with the command (so `generate:` fills it at dispatch) and is
  never a transport input. The handler's `identity_fn` resolves the natural key
  to the aggregate's identity; when it finds none (`{:ok, nil}`), `identify/2`
  uses this identity instead, so the create runs in an actor keyed by the new
  id and `stamp_identity` gives it to the aggregate. A create that loses a race
  to the natural key's unique index is retried once, resolving to the winner.
  """
  defmacro create_identity(do: block) do
    quote do
      defmodule CreateIdentity do
        @moduledoc "Identity a create gives the new aggregate (see `create_identity/1`)."
        use Dobro.App.Schema,
          defaults: [required: true]

        schema(do: unquote(block))
      end

      def __create_identity__, do: CreateIdentity
    end
  end

  @doc "A create identity of one field, as `identity/3` is for `identity`."
  defmacro create_identity(name, type, opts \\ []) do
    field = {:field, [], [name, type, opts]}
    quote do: create_identity(do: unquote(field))
  end

  defmacro payload(do: block) do
    quote do
      defmodule Payload do
        @moduledoc "Input fields accepted by this command."
        use Dobro.App.Schema

        schema(do: unquote(block))
      end

      @payload_module Payload
      def __payload__, do: Payload
    end
  end

  defmacro payload(contract) do
    quote do
      @payload_module unquote(contract)
      def __payload__, do: unquote(contract)
    end
  end
end
