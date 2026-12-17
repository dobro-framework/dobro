defmodule Dobro.App.Command.StrategyTest do
  use ExUnit.Case, async: false

  alias Dobro.App.Command.{
    EventDeliveryStrategy,
    ExecutionStrategy,
    PersistenceStrategy,
    Strategy
  }

  setup do
    on_exit(fn ->
      Application.delete_env(:dobro_cqrs, :execution_strategy)
      Application.delete_env(:dobro_cqrs, :persistence_strategy)
      Application.delete_env(:dobro_cqrs, :event_delivery_strategy)
      Application.delete_env(:dobro_cqrs, :event_store)
    end)

    :ok
  end

  test "resolve/2 uses hardcoded defaults when nothing is configured" do
    Application.delete_env(:dobro_cqrs, :execution_strategy)

    strategies = Strategy.resolve(nil, [])

    assert strategies.execution == ExecutionStrategy.resolve(:actor_when_identified)
    assert strategies.persistence == {PersistenceStrategy.Stateful, [event_store: false]}
    assert strategies.event_delivery == EventDeliveryStrategy.resolve(:none)
  end

  test "resolve/2 honours explicit strategy configuration" do
    Application.put_env(:dobro_cqrs, :execution_strategy, :inline)
    Application.put_env(:dobro_cqrs, :persistence_strategy, :stateful)
    Application.put_env(:dobro_cqrs, :event_delivery_strategy, :none)

    strategies = Strategy.resolve(nil, [])

    assert strategies.execution == ExecutionStrategy.resolve(:inline)
    assert strategies.persistence == {PersistenceStrategy.Stateful, [event_store: false]}
    assert strategies.event_delivery == EventDeliveryStrategy.resolve(:none)
  end

  test "resolve/2 prefers handle options over application config" do
    Application.put_env(:dobro_cqrs, :execution_strategy, :inline)

    strategies = Strategy.resolve(nil, execution_strategy: :actor_when_identified)

    assert strategies.execution == ExecutionStrategy.resolve(:actor_when_identified)
  end

  defmodule Journaled do
    use Dobro.Domain.Aggregate,
      stream: "strategy.journaled",
      persistence_strategy: :stateful,
      event_store: true

    state do
      field :name, :string
    end
  end

  defmodule Sourced do
    use Dobro.Domain.Aggregate, stream: "strategy.sourced", persistence_strategy: :event_sourced

    state do
      field :name, :string
    end
  end

  defmodule Undeclared do
    use Dobro.Domain.Aggregate, stream: "strategy.undeclared"

    state do
      field :name, :string
    end
  end

  defmodule JournalingHandler do
    def __handler_strategy_opts__, do: [event_store: true]
  end

  describe "event_store" do
    test "resolve/3 reads event_sourced persistence from the aggregate" do
      strategies = Strategy.resolve(nil, [], Sourced)

      assert strategies.persistence == PersistenceStrategy.resolve(:event_sourced)
    end

    test "persistence is the aggregate's: a handler or handle naming it is refused" do
      assert_raise ArgumentError,
                   ~r/:persistence_strategy belong to the aggregate .* not to handle/,
                   fn ->
                     Strategy.resolve(nil, persistence_strategy: :event_sourced)
                   end

      assert_raise ArgumentError, ~r/:event_store belong to the aggregate .* not to handle/, fn ->
        Strategy.resolve(nil, event_store: true)
      end

      assert_raise ArgumentError, ~r/not to defcommand_handler/, fn ->
        Strategy.resolve(JournalingHandler, [], Undeclared)
      end
    end

    test "is off by default, carried to the stateful strategy as its opts" do
      assert Strategy.resolve(nil, []).persistence ==
               {PersistenceStrategy.Stateful, [event_store: false]}
    end

    test "is read from application config, then the aggregate's declaration" do
      Application.put_env(:dobro_cqrs, :event_store, true)
      assert Strategy.resolve(nil, [], Undeclared).persistence == stateful(event_store: true)

      Application.put_env(:dobro_cqrs, :event_store, false)
      assert Strategy.resolve(nil, [], Journaled).persistence == stateful(event_store: true)
    end

    test "the aggregate's persistence strategy is read the same way, above the config" do
      Application.put_env(:dobro_cqrs, :persistence_strategy, :event_sourced)

      assert Strategy.resolve(nil, [], Undeclared).persistence ==
               PersistenceStrategy.resolve(:event_sourced)

      assert Strategy.resolve(nil, [], Journaled).persistence == stateful(event_store: true)
    end

    test "event_sourced implies it, and refuses event_store: false" do
      assert Strategy.resolve(nil, [], Sourced).persistence ==
               PersistenceStrategy.resolve(:event_sourced)

      assert_raise ArgumentError, ~r/cannot be combined with event_store: false/, fn ->
        defmodule SourcedWithoutStore do
          use Dobro.Domain.Aggregate,
            stream: "strategy.sourced_without_store",
            persistence_strategy: :event_sourced,
            event_store: false

          state do
            field :name, :string
          end
        end

        Strategy.resolve(nil, [], SourcedWithoutStore)
      end
    end

    test "must be a boolean" do
      Application.put_env(:dobro_cqrs, :event_store, :yes)

      assert_raise ArgumentError, ~r/event_store must be true or false/, fn ->
        Strategy.resolve(nil, [], Undeclared)
      end
    end

    test "an explicit module tuple in the config keeps its own event_store" do
      Application.put_env(
        :dobro_cqrs,
        :persistence_strategy,
        {PersistenceStrategy.Stateful, [event_store: true]}
      )

      assert Strategy.resolve(nil, [], Undeclared).persistence == stateful(event_store: true)
    end

    defp stateful(opts), do: {PersistenceStrategy.Stateful, opts}
  end

  test "resolve/2 carries after_persist from handle options" do
    fun = fn _uow, _tenant -> :ok end

    strategies = Strategy.resolve(nil, after_persist: fun)

    assert strategies.after_persist == fun
  end
end
