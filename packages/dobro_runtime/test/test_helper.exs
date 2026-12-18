# Routes need an authorizer; tests allow every actor unless they set one.
Application.put_env(:dobro_cqrs, :authorizer, Dobro.App.Authorizer.AllowAll)

# The event transport tests need Postgres. DOBRO_TEST_DATABASE_URL overrides
# the local default.
repo = Dobro.Runtime.TestRepo

Application.put_env(:dobro_runtime, repo,
  url:
    System.get_env("DOBRO_TEST_DATABASE_URL") ||
      "ecto://#{System.get_env("USER", "postgres")}@localhost/dobro_runtime_test",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 10,
  log: false
)

Application.put_env(:dobro_ecto, :repo, repo)

day = :timer.hours(24)

for key <- [:domain_events, :integration_events] do
  Application.put_env(:dobro_runtime, key,
    outbox: {:postgres, retention: 7 * day},
    transport: {:postgres, concurrency: 1, mode: :manual},
    inbox: :none,
    dead_letters: {:postgres, retention: 90 * day},
    prune_interval: :timer.hours(1)
  )
end

config = repo.config()

case Ecto.Adapters.Postgres.storage_up(config) do
  :ok -> :ok
  {:error, :already_up} -> :ok
  {:error, reason} -> raise "could not create the dobro_runtime test database: #{inspect(reason)}"
end

{:ok, _} = repo.start_link()

# Each Dobro version is a migration of its own, so a test database made at
# an earlier version is brought up to date (`up/0` is idempotent).
Ecto.Migrator.run(
  repo,
  [
    {Dobro.Ecto.Migrations.Events.current_version(), Dobro.Runtime.TestRepo.EventsMigration},
    {1000 + Dobro.Ecto.Migrations.EventStore.current_version(),
     Dobro.Runtime.TestRepo.EventStoreMigration}
  ],
  :up,
  all: true,
  log: false
)

# Test handlers record their effects here, to check each is applied once.
repo.query!(
  "CREATE TABLE IF NOT EXISTS public.test_effects (handler text NOT NULL, event_id text NOT NULL)"
)

# A stateful aggregate's rows, for the tests of saving a row with its history.
repo.query!(
  "CREATE TABLE IF NOT EXISTS public.test_plans (case_id bigint PRIMARY KEY, name text, version integer NOT NULL)"
)

Ecto.Adapters.SQL.Sandbox.mode(repo, :manual)

ExUnit.start()
