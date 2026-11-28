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
  defstruct [:payload, :message_identity, :version]

  @doc "A domain event with a fresh message id."
  def new(payload \\ %{}, version \\ 1) do
    %__MODULE__{
      payload: payload,
      message_identity: Dobro.Domain.Messages.MessageIdentity.new!(%{id: Ecto.UUID.generate()}),
      version: version
    }
  end
end
