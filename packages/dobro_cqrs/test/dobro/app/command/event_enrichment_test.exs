defmodule Dobro.App.Command.EventEnrichmentTest do
  use ExUnit.Case, async: true

  alias Dobro.App.Auth.SystemActor
  alias Dobro.App.Auth.TenantContext
  alias Dobro.App.Command.EventEnrichment
  alias Dobro.Domain.Messages.Actor
  alias Dobro.Domain.Messages.EventMetadata
  alias Dobro.Domain.Messages.MessageIdentity
  alias Dobro.Infra.Data.WriteRepo.UnitOfWork

  defmodule Aggregate do
    defstruct [:id, :name]
  end

  defmodule Created do
    defstruct [:id, :version, :metadata, :payload]
  end

  defmodule CreatedPayload do
    defstruct [:id, :name]
  end

  defmodule Bare do
    defstruct [:payload]
  end

  defp message_identity,
    do: MessageIdentity.new!(%{id: "command-id", correlation_id: "corr-1", causation_id: "root"})

  defp unit_of_work do
    UnitOfWork.new(%{aggregate: %Aggregate{id: 42, name: "Acme"}, schema: nil})
  end

  describe "enrich/4" do
    test "fills nil payload ids from the persisted aggregate" do
      event = %Created{id: "event-id", payload: %{id: nil, name: "Acme"}}

      assert [%Created{payload: %{id: 42}}] =
               EventEnrichment.enrich([event], message_identity(), unit_of_work())
    end

    test "leaves payload ids that are already set" do
      event = %Created{id: "event-id", payload: %{id: 7, name: "Acme"}}

      assert [%Created{payload: %{id: 7}}] =
               EventEnrichment.enrich([event], message_identity(), unit_of_work())
    end

    test "fills a struct payload's blank identity field" do
      event = %Created{id: "event-id", payload: %CreatedPayload{id: nil, name: "Acme"}}

      assert [%Created{payload: %CreatedPayload{id: 42}}] =
               EventEnrichment.enrich([event], message_identity(), unit_of_work())
    end

    test "adds nothing a payload does not carry, and never the tenant" do
      event = %Created{id: "event-id", payload: %{name: "Acme"}}
      tenant = TenantContext.new(%{id: 9, identifier: "acme"})

      assert [%Created{payload: payload}] =
               EventEnrichment.enrich([event], message_identity(), unit_of_work(), tenant)

      assert payload == %{name: "Acme"}
    end
  end

  describe "stamp_metadata/4" do
    @at ~U[2026-01-02 03:04:05Z]

    test "sets correlation and causation from the command, the tenant, the actor and the time" do
      event = %Created{id: "event-id", payload: %{id: 1}}
      tenant = TenantContext.new(%{id: 9, identifier: "acme"})
      actor = %{type: "user", id: 5, first_name: "Ada", last_name: "Lovelace"}

      assert [%Created{id: "event-id", metadata: metadata}] =
               EventEnrichment.stamp_metadata([event], message_identity(), tenant,
                 actor: actor,
                 occurred_at: @at
               )

      assert %EventMetadata{
               correlation_id: "corr-1",
               causation_id: "command-id",
               tenant_id: 9,
               actor: %Actor{type: "user", id: 5, name: "Ada Lovelace"},
               occurred_at: @at
             } = metadata
    end

    test "a command without a correlation starts one" do
      event = %Created{id: "event-id", payload: %{}}

      assert [%Created{metadata: %{correlation_id: "command-id", causation_id: "command-id"}}] =
               EventEnrichment.stamp_metadata(
                 [event],
                 MessageIdentity.new!(%{id: "command-id"}),
                 nil,
                 actor: %{type: "user", id: 5}
               )
    end

    test "a global context has no tenant" do
      event = %Created{id: "event-id", payload: %{}}

      assert [%Created{metadata: %{tenant_id: nil}}] =
               EventEnrichment.stamp_metadata(
                 [event],
                 message_identity(),
                 Dobro.App.Auth.GlobalContext.new(),
                 actor: %{type: "user", id: 5}
               )
    end

    test "the actor's own name wins over the derived one" do
      event = %Created{id: "event-id", payload: %{}}
      actor = %{type: "user", id: 5, name: "Countess", first_name: "Ada"}

      assert [%Created{metadata: %{actor: %Actor{name: "Countess"}}}] =
               EventEnrichment.stamp_metadata([event], message_identity(), nil, actor: actor)
    end

    test "names non-user actors by their type, id and email" do
      event = %Created{id: "event-id", payload: %{}}

      assert [
               %Created{
                 metadata: %{actor: %Actor{type: "admin", id: 3, name: "admin@example.com"}}
               }
             ] =
               EventEnrichment.stamp_metadata([event], message_identity(), nil,
                 actor: %{type: "admin", id: 3, email: "admin@example.com"}
               )
    end

    test "the system actor and a missing actor are recorded as such" do
      event = %Created{id: "event-id", payload: %{}}

      assert [%Created{metadata: %{actor: %Actor{type: "system", id: nil, name: nil}}}] =
               EventEnrichment.stamp_metadata([event], message_identity(), nil,
                 actor: %SystemActor{}
               )

      assert [%Created{metadata: %{actor: %Actor{type: "anonymous"}, occurred_at: %DateTime{}}}] =
               EventEnrichment.stamp_metadata([event], message_identity(), nil)
    end

    test "leaves the payload alone and skips events without a metadata field" do
      event = %Created{id: "event-id", payload: %{id: 1, name: "Acme"}}
      bare = %Bare{payload: %{}}

      assert [%Created{payload: %{id: 1, name: "Acme"}}, ^bare] =
               EventEnrichment.stamp_metadata([event, bare], message_identity(), nil,
                 actor: %{type: "user", id: 5}
               )
    end
  end

  describe "display_name/1" do
    test "prefers first and last name over the username" do
      actor = %{first_name: "Ada", last_name: "Lovelace", username: "ada"}
      assert EventEnrichment.display_name(actor) == "Ada Lovelace"
      assert EventEnrichment.display_name(%{actor | last_name: nil}) == "Ada"
    end

    test "falls back to the username, then the email, when the names are blank" do
      assert EventEnrichment.display_name(%{first_name: nil, last_name: " ", username: "ada"}) ==
               "ada"

      assert EventEnrichment.display_name(%{email: "ada@example.com"}) == "ada@example.com"
      assert EventEnrichment.display_name(%{}) == nil
    end
  end

  describe "stamp_identity/2" do
    defmodule Ref do
      use Dobro.Domain.ValueObject

      schema do
        field :type, :string
        field :id, :string
      end
    end

    defmodule RefContract do
      use Dobro.Contract

      defcontract Ref do
        field :type, :string
        field :id, :string
      end
    end

    defmodule Keyed do
      use Dobro.Domain.Aggregate, stream: "event_enrichment.keyed"

      identity :subject, Ref

      state do
        field :name, :string
      end
    end

    test "loads the command's contract as the aggregate field's value object" do
      {:ok, subject} = RefContract.Ref.new(%{type: "case", id: "c-1"})

      assert %Keyed{subject: %Ref{type: "case", id: "c-1"}} =
               EventEnrichment.stamp_identity(%Keyed{}, %{subject: subject})
    end

    test "loads a plain map as the value object" do
      assert %Keyed{subject: %Ref{type: "case", id: "c-1"}} =
               EventEnrichment.stamp_identity(%Keyed{}, %{subject: %{type: "case", id: "c-1"}})
    end

    test "keeps scalar identities as they are" do
      assert %Aggregate{id: 7} = EventEnrichment.stamp_identity(%Aggregate{}, %{id: 7})
    end
  end
end
