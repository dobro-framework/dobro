defmodule Dobro.Runtime.EventCase do
  @moduledoc """
  Tests against the Postgres test repo, with the event tables migrated by
  `Dobro.Ecto.Migrations.Events` and `Dobro.Ecto.Migrations.EventStore`.

  Each test runs in a sandbox transaction. Tag a test `:no_sandbox` when it
  needs real concurrent transactions; it then truncates the event tables when
  it ends.

  `register_handlers/1` sets the domain and integration handlers the ports
  resolve, and `configure_events/1` overrides the events config, both for the
  test only. Tests using them must not be async.
  """

  use ExUnit.CaseTemplate

  alias Dobro.Runtime.TestRepo
  alias Ecto.Adapters.SQL.Sandbox

  @tables ~w(shared.domain_event_outbox shared.integration_event_outbox
             shared.integration_subscriptions shared.integration_dead_letters
             shared.event_inbox event_store.domain_events public.test_effects
             public.test_plans)

  using do
    quote do
      import Dobro.Runtime.EventCase
      alias Dobro.Runtime.TestRepo
    end
  end

  setup tags do
    if tags[:no_sandbox] do
      :ok = Sandbox.checkout(TestRepo, sandbox: false)
      on_exit(&truncate/0)
    else
      :ok = Sandbox.checkout(TestRepo)
    end

    register_handlers([])
    :ok
  end

  @doc """
  Lets processes the test starts (pollers, the cursor init) use the test's
  connection. For `:no_sandbox` tests of running mode.
  """
  def share_connection do
    Sandbox.mode(TestRepo, {:shared, self()})
    ExUnit.Callbacks.on_exit(fn -> Sandbox.mode(TestRepo, :manual) end)
  end

  @doc "Empties the event tables (for `:no_sandbox` tests)."
  def truncate do
    Sandbox.unboxed_run(TestRepo, fn ->
      TestRepo.query!("TRUNCATE #{Enum.join(@tables, ", ")} RESTART IDENTITY")
    end)
  end

  @doc "Registers handlers for this test: `domain: [...]`, `integration: [...]`."
  def register_handlers(handlers) do
    previous = Application.fetch_env(:dobro_spec, :adapter_registry)
    Application.put_env(:dobro_spec, :adapter_registry, __MODULE__.Registry)

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:dobro_spec, :adapter_registry, value)
        :error -> Application.delete_env(:dobro_spec, :adapter_registry)
      end
    end)

    put_env(:test_domain_handlers, Keyword.get(handlers, :domain, []))
    put_env(:test_integration_handlers, Keyword.get(handlers, :integration, []))
  end

  @doc "Overrides keys of one log's events config for this test."
  def configure_events(log, overrides) do
    key = if log == :domain, do: :domain_events, else: :integration_events
    put_env(key, Keyword.merge(Application.fetch_env!(:dobro_runtime, key), overrides))
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:dobro_runtime, key)
    Application.put_env(:dobro_runtime, key, value)

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:dobro_runtime, key, value)
        :error -> Application.delete_env(:dobro_runtime, key)
      end
    end)
  end

  @doc """
  Inserts a domain outbox row in its own transaction, as a command would.
  Returns the event's message id.
  """
  def stage_domain(stream, event, opts \\ []) do
    TestRepo.transaction(fn ->
      Dobro.Runtime.Outbox.stage(:domain, [event], %{
        stream_name: stream,
        partition_key: Keyword.get(opts, :partition_key)
      })
    end)

    event.id
  end

  @doc "Publishes an integration event in its own transaction."
  def publish(topic, event_name, attrs \\ %{}) do
    id = Map.get(attrs, :id, Ecto.UUID.generate())

    {:ok, :ok} =
      TestRepo.transaction(fn ->
        Dobro.Integration.publish(
          Map.merge(
            %{
              id: id,
              topic: topic,
              event_name: event_name,
              subject_type: "thing",
              subject_id: "s1"
            },
            attrs
          )
        )
      end)

    id
  end

  @doc "Records an effect of `handler` for `event_id` (in the caller's transaction)."
  def record_effect(handler, event_id) do
    TestRepo.query!("INSERT INTO public.test_effects (handler, event_id) VALUES ($1, $2)", [
      inspect(handler),
      to_string(event_id)
    ])

    :ok
  end

  @doc "The event ids `handler` applied, in order."
  def effects(handler) do
    %{rows: rows} =
      TestRepo.query!(
        "SELECT event_id FROM public.test_effects WHERE handler = $1 ORDER BY ctid",
        [
          inspect(handler)
        ]
      )

    List.flatten(rows)
  end

  defmodule Registry do
    @moduledoc false

    def resolve_all(port, opts \\ [])

    def resolve_all(Dobro.Ports.EventHandler, opts) do
      handlers = Application.get_env(:dobro_runtime, :test_domain_handlers, [])

      if Keyword.get(opts, :for, [])[:integration],
        do: Enum.filter(handlers, &function_exported?(&1, :__integration_events__, 0)),
        else: handlers
    end

    def resolve_all(Dobro.Ports.IntegrationEventHandler, _opts),
      do: Application.get_env(:dobro_runtime, :test_integration_handlers, [])

    def resolve_all(_port, _opts), do: []
  end
end
