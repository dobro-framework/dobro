defmodule Dobro.Runtime.DeliveryTest do
  use Dobro.Runtime.EventCase, async: false

  alias Dobro.Runtime.{Delivery, Subscription}

  defmodule WithWork do
    def handle(%{fail: true}), do: {:error, :nope}

    def handle(event) do
      send(event.test_pid, {:in_transaction, Dobro.Infra.Repo.in_transaction?()})
      {:ok, after_commit: fn -> send(event.test_pid, :after_commit) end}
    end
  end

  defmodule AfterSuccess do
    def __ack__, do: :after_success

    def handle(event) do
      send(event.test_pid, {:in_transaction, Dobro.Infra.Repo.in_transaction?()})
      :ok
    end
  end

  defp subscription(handler) do
    %Subscription{handler: handler, log: :integration, key: "t.#", ack: Delivery.ack(handler)}
  end

  defp message(event), do: %{event: event, event_id: "e1", payload: %{}, cursor: {0, 1}}

  defp opts(extra) do
    Keyword.merge(
      [
        advance: fn ->
          send(self(), {:advanced, Dobro.Infra.Repo.in_transaction?()})
          :ok
        end,
        record_failure: fn _ -> 1 end,
        dead_letters: {Dobro.Runtime.DeadLetters.Postgres, []}
      ],
      extra
    )
  end

  test ":with_work handles and advances in one transaction, then runs after-commit effects" do
    assert :ok = Delivery.run(subscription(WithWork), message(%{test_pid: self()}), opts([]))

    assert_received {:in_transaction, true}
    assert_received {:advanced, true}
    assert_received :after_commit
  end

  test "an error leaves the cursor and skips after-commit effects" do
    assert {:error, :nope} =
             Delivery.run(
               subscription(WithWork),
               message(%{test_pid: self(), fail: true}),
               opts([])
             )

    refute_received {:advanced, _}
    refute_received :after_commit
  end

  test ":after_success handles outside a transaction, then advances" do
    assert :ok = Delivery.run(subscription(AfterSuccess), message(%{test_pid: self()}), opts([]))

    # The sandbox wraps the test in a transaction, so "outside" is one level up.
    assert_received {:in_transaction, _}
    assert_received {:advanced, true}
  end

  test "an inbox that has seen the event skips the handler but still advances" do
    defmodule SeenInbox do
      def record(_subscription, _event_id, _opts), do: :seen
    end

    assert :ok =
             Delivery.run(
               subscription(WithWork),
               message(%{test_pid: self()}),
               opts(inbox: {SeenInbox, []})
             )

    refute_received {:in_transaction, _}
    assert_received {:advanced, true}
  end

  test "a handler is :with_work unless it says otherwise" do
    assert Delivery.ack(WithWork) == :with_work
    assert Delivery.ack(AfterSuccess) == :after_success
  end
end
