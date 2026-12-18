defmodule Dobro.App.Api.CausedByTest do
  # A command run with a context that names what it is done on behalf of
  # (`ExecutionContext.caused_by/2`) carries that message's correlation and
  # names it as its causation; otherwise it starts a correlation of its own.
  use ExUnit.Case, async: true

  alias Dobro.App.Auth.{AuthContext, SystemActor, TenantContext}
  alias Dobro.App.ExecutionContext
  alias Dobro.Domain.Messages.MessageIdentity

  defmodule Commands do
    use Dobro.App.CommandDefinition

    defcommand Poke do
      payload do
        field :id, :id
      end
    end
  end

  # Answers with the command as the route built it.
  defmodule Handler do
    def execute(command, _context), do: {:ok, command.message_identity}
  end

  defmodule PokesPort do
    use Dobro.Spec.Port
  end

  defmodule PokesApi do
    use Dobro.App.Api,
      port: Dobro.App.Api.CausedByTest.PokesPort,
      context: {Dobro.App.Api.CausedByTest, :pokes},
      surfaces: []

    route :poke, command: Commands.Poke, to: Handler, policy: :public
  end

  defp context do
    ExecutionContext.new(
      auth_context: AuthContext.new(actor: SystemActor.new()),
      tenant: TenantContext.new(id: 1)
    )
  end

  test "a command run on behalf of an event takes its correlation and names it as its cause" do
    event = %{id: "evt-1", metadata: %{correlation_id: "corr-1", causation_id: "cmd-0"}}

    assert {:ok, %MessageIdentity{id: id, correlation_id: "corr-1", causation_id: "evt-1"}} =
             PokesApi.poke(%{id: 7}, ExecutionContext.caused_by(context(), event))

    assert id != "evt-1"
  end

  test "a command run with no cause starts its own correlation" do
    assert {:ok, %MessageIdentity{id: id, correlation_id: id, causation_id: id}} =
             PokesApi.poke(%{id: 7}, context())
  end
end
