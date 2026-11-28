defmodule Dobro.Runtime.Events.Supervisor do
  @moduledoc """
  Supervises `Dobro.Runtime.Events.child_specs/0`: the cursor init, the
  transport's processes and the pruner of each log.

  Start it after the repo, the PubSub and `Dobro.Runtime.Registry`:

      children = [
        MyApp.Repo,
        {Phoenix.PubSub, name: MyApp.PubSub},
        {Registry, keys: :unique, name: Dobro.Runtime.Registry},
        Dobro.Runtime.Events.Supervisor
      ]

  It checks the events config when it starts, and fails to start on a
  combination that cannot work.
  """

  use Supervisor

  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl Supervisor
  def init(_opts) do
    Supervisor.init(Dobro.Runtime.Events.child_specs(), strategy: :one_for_one)
  end
end
