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

  test "resolve/2 supports event_sourced persistence" do
    strategies = Strategy.resolve(nil, persistence_strategy: :event_sourced)

    assert strategies.persistence == PersistenceStrategy.resolve(:event_sourced)
  end

  defmodule Journaled do
    use Dobro.Domain.Aggregate, persistence_strategy: :stateful, event_store: true

    state do
      field :name, :string
    end
  end

  defmodule Sourced do
    use Dobro.Domain.Aggregate, persistence_strategy: :event_sourced

    state do
      field :name, :string
    end
  end

  defmodule Undeclared do
    use Dobro.Domain.Aggregate

    state do
      field :name, :string
    end
  end

  defmodule JournalingHandler do
    def __handler_strategy_opts__, do: [event_store: true]
  end

  describe "event_store" do
    test "is off by default, carried to the stateful strategy as its opts" do
      assert Strategy.resolve(nil, []).persistence ==
               {PersistenceStrategy.Stateful, [event_store: false]}
    end

    test "is read from application config, then the aggregate, then the handler, then the handle" do
      Application.put_env(:dobro_cqrs, :event_store, true)
      assert Strategy.resolve(nil, [], Undeclared).persistence == stateful(event_store: true)

      Application.delete_env(:dobro_cqrs, :event_store)
      assert Strategy.resolve(nil, [], Journaled).persistence == stateful(event_store: true)

      assert Strategy.resolve(JournalingHandler, [], Undeclared).persistence ==
               stateful(event_store: true)

      assert Strategy.resolve(JournalingHandler, [event_store: false], Journaled).persistence ==
               stateful(event_store: false)
    end

    test "the aggregate's persistence strategy is read too, below the handler's" do
      assert Strategy.resolve(nil, [], Sourced).persistence ==
               PersistenceStrategy.resolve(:event_sourced)

      assert Strategy.resolve(nil, [persistence_strategy: :stateful], Sourced).persistence ==
               stateful(event_store: false)
    end

    test "event_sourced implies it, and refuses event_store: false" do
      assert Strategy.resolve(nil, persistence_strategy: :event_sourced, event_store: true).persistence ==
               PersistenceStrategy.resolve(:event_sourced)

      assert_raise ArgumentError, ~r/cannot be combined with event_store: false/, fn ->
        Strategy.resolve(nil, persistence_strategy: :event_sourced, event_store: false)
      end
    end

    test "must be a boolean" do
      assert_raise ArgumentError, ~r/event_store must be true or false/, fn ->
        Strategy.resolve(nil, event_store: :yes)
      end
    end

    test "an explicit module tuple keeps its own event_store" do
      assert Strategy.resolve(nil,
               persistence_strategy: {PersistenceStrategy.Stateful, [event_store: true]}
             ).persistence == stateful(event_store: true)
    end

    defp stateful(opts), do: {PersistenceStrategy.Stateful, opts}
  end

  test "resolve/2 carries after_persist from handle options" do
    fun = fn _uow, _tenant -> :ok end

    strategies = Strategy.resolve(nil, after_persist: fun)

    assert strategies.after_persist == fun
  end
end
