defmodule Dobro.App.CommandHandler.CreateIdentityTest do
  # A command that locates its aggregate by a natural key creates under its
  # `create_identity` when the key finds nothing, and retries once when another
  # create of the same key got there first.
  use ExUnit.Case, async: true

  alias Dobro.App.CommandHandler.Pipeline
  alias Dobro.Error
  alias Dobro.Infra.Data.WriteRepo.UnitOfWork

  @winner "0190a1b2-c3d4-7e5f-8a6b-000000000001"
  @v7 ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

  defmodule EnsureThing do
    use Dobro.App.Command

    identity do
      field :subject_id, :string
      field :identifier, :string
    end

    create_identity do
      field :id, :uuid, generate: {Dobro.Domain.Id, :generate}
    end

    load :optional

    payload do
      field :name, :string
    end
  end

  defmodule RemoveThing do
    use Dobro.App.Command

    identity do
      field :subject_id, :string
      field :identifier, :string
    end
  end

  # Stands in for the actor: records the identity it was keyed by, and refuses
  # the first create on the natural key's unique index when told to.
  defmodule StubExecution do
    @behaviour Dobro.App.Command.ExecutionStrategy

    import Dobro.Pipeline

    @impl true
    def execute(pipeline, _call_fn, _aggregate_module, _opts, _strategies) do
      calls = Process.get(:calls, []) ++ [pipeline.state.identity]
      Process.put(:calls, calls)

      if Process.get(:lose_first_race, false) and length(calls) == 1 do
        merge_errors(pipeline, [
          Error.new(:invalid,
            path: :identifier,
            description: "already exists",
            context: %{constraint: :unique, constraint_name: "things_identifier_unique"}
          )
        ])
      else
        unit_of_work = %UnitOfWork{aggregate: pipeline.state.identity}
        put_in(pipeline.state.unit_of_work, unit_of_work)
      end
    end
  end

  defp command(module \\ EnsureThing) do
    {:ok, command} = module.new(%{subject_id: "case-1", identifier: "call", name: "Call"})
    command
  end

  defp context do
    %Dobro.App.ExecutionContext{
      tenant: Dobro.App.Auth.TenantContext.new(%{id: 1, identifier: "acme"})
    }
  end

  defp run(command, identity_fn) do
    command
    |> Pipeline.pipeline(context(),
      identity_fn: identity_fn,
      execution_strategy: {StubExecution, []}
    )
    |> Pipeline.execute_command(:ensure, __MODULE__, nil)
  end

  test "the create identity is generated with the command, apart from its lookup identity" do
    command = command()

    assert %{subject_id: "case-1", identifier: "call"} = command.identity
    assert command.create_identity.id =~ @v7
  end

  test "a natural key that finds the aggregate keys the command by its id" do
    assert {:ok, _} = run(command(), fn _key, _ctx -> {:ok, %{id: @winner}} end)
    assert Process.get(:calls) == [%{id: @winner}]
  end

  test "a natural key that finds nothing creates under the create identity" do
    command = command()

    assert {:ok, _} = run(command, fn _key, _ctx -> {:ok, nil} end)
    assert Process.get(:calls) == [%{id: command.create_identity.id}]
  end

  test "a create that loses the race to the natural key is retried, and finds the winner" do
    Process.put(:lose_first_race, true)
    command = command()

    # First the natural key finds nothing; by the retry, the winner exists.
    identity_fn = fn _key, _ctx ->
      if Process.get(:calls), do: {:ok, %{id: @winner}}, else: {:ok, nil}
    end

    assert {:ok, _} = run(command, identity_fn)
    assert Process.get(:calls) == [%{id: command.create_identity.id}, %{id: @winner}]
  end

  test "a command found by its id is not retried on a unique constraint" do
    Process.put(:lose_first_race, true)

    assert {:error, [%Error{context: %{constraint: :unique}}]} =
             run(command(), fn _key, _ctx -> {:ok, %{id: @winner}} end)

    assert length(Process.get(:calls)) == 1
  end

  test "a command without a create identity keeps a miss as no identity" do
    pipeline =
      RemoveThing
      |> command()
      |> Pipeline.pipeline(context(), [])
      |> Pipeline.identify(identity_fn: fn _key, _ctx -> {:ok, nil} end, identify: :get_by)

    assert pipeline.state.identity == nil
  end
end
