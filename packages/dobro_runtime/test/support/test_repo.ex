defmodule Dobro.Runtime.TestRepo do
  @moduledoc false
  use Ecto.Repo, otp_app: :dobro_runtime, adapter: Ecto.Adapters.Postgres
end

defmodule Dobro.Runtime.TestRepo.EventsMigration do
  @moduledoc false
  use Ecto.Migration

  def up, do: Dobro.Ecto.Migrations.Events.up()
  def down, do: Dobro.Ecto.Migrations.Events.down()
end
