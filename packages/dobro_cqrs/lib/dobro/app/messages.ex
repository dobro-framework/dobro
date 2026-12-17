defmodule Dobro.App.Messages do
  @moduledoc false

  alias Dobro.Domain.Messages.Actor, as: DomainActor
  alias Dobro.Domain.Messages.EventMetadata, as: DomainEventMetadata
  alias Dobro.Domain.Messages.MessageIdentity, as: DomainMessageIdentity

  defmodule MessageIdentity do
    @moduledoc false
    defdelegate new(value), to: DomainMessageIdentity
    defdelegate new!(value), to: DomainMessageIdentity
    defdelegate corresponding_to(message_identity), to: DomainMessageIdentity
    defdelegate corresponding_to(new_identity, message_identity), to: DomainMessageIdentity
  end

  defmodule Actor do
    @moduledoc false
    defdelegate new(value), to: DomainActor
    defdelegate new!(value), to: DomainActor
  end

  defmodule EventMetadata do
    @moduledoc false
    defdelegate new(value), to: DomainEventMetadata
    defdelegate new!(value), to: DomainEventMetadata
  end
end

defmodule Dobro.App.Id do
  @moduledoc false
  defdelegate generate, to: Dobro.Domain.Id
end
