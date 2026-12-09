defmodule Dobro.Runtime.Delivery do
  @moduledoc """
  Runs one handler invocation in the ack mode the handler declared.

  The transport passes the message it read and two functions:

  - `advance` moves the subscription's cursor past the message and returns
    `:ok`, or `:stale` when the cursor moved under it (another delivery won).
  - `record_failure` counts a failure and returns the count so far.

  `:with_work` (the default) calls `handle/1` inside a transaction with the
  inbox record and the cursor move, so the handler's writes, the inbox row and
  the cursor commit together, or not at all. `:after_success` calls `handle/1`
  with no transaction open and moves the cursor only after `:ok`.

  A handler returns `:ok`, `{:ok, after_commit: fun | [fun]}` or
  `{:error, reason}`. A raised exception counts as an error. After
  `max_failures` errors, the message goes to the dead-letter port and the
  cursor moves past it, so later messages flow.

  After-commit functions run only after a successful commit, at most once.
  Use them for notifications such as Absinthe publishes, never for state.
  """

  require Logger

  alias Dobro.Infra.Repo
  alias Dobro.Runtime.Subscription

  @default_timeout 5_000
  @max_failures 5
  @stale {__MODULE__, :stale}

  @type result :: :ok | :stale | {:error, term()} | {:dead_letter, term()}

  @doc """
  Delivers `message` (`:event`, `:event_id`, `:payload`) to the subscription's handler.

  Options: `:advance`, `:record_failure` (required), `:inbox` and
  `:dead_letters` (`{module, opts}`), `:max_failures`, `:timeout`.
  """
  @spec run(Subscription.t(), map(), keyword()) :: result()
  def run(%Subscription{} = subscription, message, opts) do
    result =
      try do
        case subscription.ack do
          :with_work -> with_work(subscription, message, opts)
          :after_success -> after_success(subscription, message, opts)
        end
      rescue
        exception ->
          {:error, {:raised, Exception.format_banner(:error, exception, __STACKTRACE__)}}
      catch
        kind, reason -> {:error, {kind, reason}}
      end

    case result do
      {:ok, effects} ->
        run_after_commit(subscription, message, effects)
        :ok

      :stale ->
        :stale

      {:error, reason} ->
        fail(subscription, message, reason, opts)
    end
  end

  @doc "The handler's ack mode: `:with_work` unless it declares `__ack__/0`."
  @spec ack(module()) :: :with_work | :after_success
  def ack(handler) do
    Code.ensure_loaded(handler)
    if function_exported?(handler, :__ack__, 0), do: handler.__ack__(), else: :with_work
  end

  defp with_work(subscription, message, opts) do
    advance = Keyword.fetch!(opts, :advance)

    transaction(opts, fn ->
      case record_inbox(subscription, message, opts) do
        :seen ->
          advance_or_rollback(advance)
          []

        :new ->
          case normalize(subscription.handler.handle(message.event)) do
            {:ok, effects} ->
              advance_or_rollback(advance)
              effects

            {:error, reason} ->
              Repo.rollback(reason)
          end
      end
    end)
  end

  defp after_success(subscription, message, opts) do
    advance = Keyword.fetch!(opts, :advance)

    with {:ok, effects} <- normalize(subscription.handler.handle(message.event)),
         {:ok, _} <-
           transaction(opts, fn ->
             _ = record_inbox(subscription, message, opts)
             advance_or_rollback(advance)
             effects
           end) do
      {:ok, effects}
    end
  end

  defp fail(subscription, message, reason, opts) do
    count = Keyword.fetch!(opts, :record_failure).(reason)
    max_failures = Keyword.get(opts, :max_failures, @max_failures)

    Logger.warning(
      "event handler #{inspect(subscription.handler)} failed on #{message.event_id} " <>
        "(#{count}/#{max_failures}): #{inspect(reason)}"
    )

    if count >= max_failures do
      advance = Keyword.fetch!(opts, :advance)
      {dead_letters, dead_letter_opts} = Keyword.fetch!(opts, :dead_letters)

      case transaction(opts, fn ->
             dead_letters.record(subscription, message, reason, dead_letter_opts)
             advance_or_rollback(advance)
             :ok
           end) do
        {:ok, :ok} ->
          :telemetry.execute([:dobro, :events, :dead_lettered], %{count: 1}, %{
            log: subscription.log,
            handler: Subscription.handler_name(subscription),
            event_id: message.event_id
          })

          {:dead_letter, reason}

        :stale ->
          :stale

        {:error, error} ->
          {:error, error}
      end
    else
      {:error, reason}
    end
  end

  defp record_inbox(subscription, message, opts) do
    case Keyword.get(opts, :inbox) do
      {inbox, inbox_opts} -> inbox.record(subscription, to_string(message.event_id), inbox_opts)
      nil -> :new
    end
  end

  defp advance_or_rollback(advance) do
    case advance.() do
      :ok -> :ok
      :stale -> Repo.rollback(@stale)
    end
  end

  defp transaction(opts, fun) do
    case Repo.transaction(fun, timeout: Keyword.get(opts, :timeout, @default_timeout)) do
      {:ok, value} -> {:ok, value}
      {:error, @stale} -> :stale
      {:error, reason} -> {:error, reason}
    end
  end

  defp normalize(:ok), do: {:ok, []}
  defp normalize({:ok, after_commit: effects}), do: {:ok, List.wrap(effects)}

  defp normalize({:ok, opts}) when is_list(opts) do
    if Keyword.keyword?(opts),
      do: {:ok, opts |> Keyword.get(:after_commit, []) |> List.wrap()},
      else: {:ok, []}
  end

  defp normalize({:ok, _}), do: {:ok, []}
  defp normalize({:error, _} = error), do: error
  defp normalize(other), do: {:error, {:unexpected_handle_result, other}}

  # Best-effort and at most once: nothing records that effects ran.
  defp run_after_commit(subscription, message, effects) do
    Enum.each(List.wrap(effects), fn
      fun when is_function(fun, 0) -> safely(subscription, fun)
      _ -> :ok
    end)

    handler = subscription.handler

    if function_exported?(handler, :after_commit, 1) do
      safely(subscription, fn -> handler.after_commit(message.event) end)
    end

    :ok
  end

  defp safely(subscription, fun) do
    fun.()
  rescue
    exception ->
      Logger.warning(
        "after-commit effect of #{inspect(subscription.handler)} failed: " <>
          Exception.message(exception)
      )
  end
end
