defmodule Dobro.App.Api.WaitForProjectionTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Dobro.App.Api
  alias Dobro.App.Api.WaitForHelpers
  alias Dobro.App.CommandHandler.State

  @pubsub __MODULE__.PubSub

  defmodule Projection do
    def __ack_stream_name__, do: "things_ack"
    def __name__, do: "things"
  end

  defmodule Reads do
    def get_thing(%{found: true}, _context), do: {:ok, %{id: 1}}
    def get_thing(_input, _context), do: {:error, :thing_not_found}
  end

  setup do
    start_supervised!({Phoenix.PubSub, name: @pubsub})
    previous = Application.get_env(:dobro_runtime, :pubsub)
    Application.put_env(:dobro_runtime, :pubsub, @pubsub)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:dobro_runtime, :pubsub, previous),
        else: Application.delete_env(:dobro_runtime, :pubsub)
    end)

    :ok
  end

  defp input, do: %{message_identity: %{id: "cmd-1"}}
  defp result, do: %State{events: [:happened], version: 2, result: %{id: 1}}

  defp wait(opts) do
    WaitForHelpers.execute_waiting({:wait_for_projection, Projection, opts}, input(), fn ->
      {:ok, result()}
    end)
  end

  defp ack(version, delay \\ 10) do
    spawn(fn ->
      Process.sleep(delay)

      Phoenix.PubSub.broadcast(
        @pubsub,
        "things_ack",
        {:projection_updated, "things", "cmd-1", version}
      )
    end)
  end

  test "answers once the projection has applied the command's version" do
    ack(1)
    ack(2, 30)

    assert {:ok, %State{notices: []}} = wait(timeout: 1_000)
  end

  test "a timeout is non-fatal by default: the result is marked pending" do
    log =
      capture_log(fn ->
        assert {:ok, %State{notices: [:projection_pending]}} = wait(timeout: 50)
      end)

    assert log =~ "the command is saved"
  end

  test "on_timeout: :error fails with projection_timeout" do
    capture_log(fn ->
      assert {:error, :projection_timeout} = wait(on_timeout: :error, timeout: 50)
    end)
  end

  test "a command with no events does not wait" do
    assert {:ok, %State{notices: []}} =
             WaitForHelpers.execute_waiting(
               {:wait_for_projection, Projection, [timeout: 10]},
               input(),
               fn -> {:ok, %State{events: [], version: 1}} end
             )
  end

  test "rejects unknown options" do
    assert_raise ArgumentError, ~r/on_timeout: must be :pending or :error/, fn ->
      wait(on_timeout: :ignore)
    end

    assert_raise ArgumentError, ~r/timeout: must be milliseconds/, fn -> wait(timeout: 0) end
  end

  test "a returning read that finds nothing gives nil when the projection is pending" do
    pending = %{result() | notices: [:projection_pending]}

    assert {:ok, %State{result: nil}} =
             Api.handle_result(Reads, :command, pending, nil, :get_thing, %{})
  end

  test "a returning read error still fails when nothing is pending" do
    assert {:error, :thing_not_found} =
             Api.handle_result(Reads, :command, result(), nil, :get_thing, %{})
  end
end
