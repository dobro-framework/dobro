defmodule Dobro.Domain.Messages do
  @moduledoc """
  Domain message contracts: a command's `MessageIdentity`, and an event's
  envelope (`EventMetadata` with its `Actor`).

  An event's identity is its `id` alone. Everything else about its recording
  (correlation, causation, tenant, actor, time) is provenance and lives in
  `metadata`. The framework carries the actor as plain data; the application
  interprets it.
  """
  use Dobro.Contract

  alias Dobro.Domain.Id

  defcontract MessageIdentity do
    field :id, :string, required: true
    field :correlation_id, :string
    field :causation_id, :string

    @doc """
    Creates a new message identity for a reply.
    """
    def corresponding_to(%MessageIdentity{} = message_identity) do
      MessageIdentity.new!(%{
        id: Id.generate(),
        correlation_id: message_identity.correlation_id,
        causation_id: message_identity.id
      })
    end

    def corresponding_to(%MessageIdentity{} = new_identity, %MessageIdentity{} = message_identity) do
      MessageIdentity.new!(%{
        id: new_identity.id,
        correlation_id: message_identity.correlation_id,
        causation_id: message_identity.id
      })
    end
  end

  defcontract Actor do
    @moduledoc """
    Who caused an event, as plain data: `type` (`"user"`, `"system"`,
    `"anonymous"`, or whatever the application's auth names), the actor's `id`
    when it has one, and its display `name` at the time.
    """

    field :type, :string, required: true
    field :id, :id
    field :name, :string
  end

  defcontract EventMetadata do
    @moduledoc """
    An event's envelope, set at commit and never at construction.

    `correlation_id` ties every message of one interaction together;
    `causation_id` is the id of the command that raised the event. `tenant_id`
    is the context's tenant (nil under a global context), `actor` who ran the
    command, and `occurred_at` when.
    """

    field :correlation_id, :string, required: true
    field :causation_id, :string, required: true
    field :tenant_id, :id
    field :actor, Actor, required: true
    field :occurred_at, :datetime, required: true
  end
end
