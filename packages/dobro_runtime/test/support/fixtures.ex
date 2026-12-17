defmodule Dobro.Runtime.TestFixtures do
  @moduledoc false

  defmodule Record do
    @moduledoc false
    defstruct [:id, :version]
  end

  defmodule RecordDeleted do
    @moduledoc false
    defstruct [:payload]
  end
end

defmodule Dobro.Runtime.TestFixtures.Happened do
  @moduledoc false
  defstruct [:id, :version, :metadata, :payload]

  @doc "A domain event with a fresh id."
  def new(payload \\ %{}, version \\ 1) do
    %__MODULE__{id: Ecto.UUID.generate(), payload: payload, version: version}
  end
end
