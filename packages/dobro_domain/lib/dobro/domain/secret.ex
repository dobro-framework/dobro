defmodule Dobro.Domain.Secret do
  @moduledoc """
  A value that must not be kept for the life of the data: a password hash, an
  invitation token.

      defevent PasswordChanged do
        payload do
          field :id, :id
          field :encrypted_password, Secret
          field :password_changed_at, :datetime
        end
      end

  It is a single-value value object, so a field of this type takes a string
  and holds a `%Secret{}`, on an event payload, a contract, an aggregate's
  state or inside another value object. Read it with `value/1`.

  A row, the outbox and an event's handlers get its value
  (`Dobro.App.DataTransfer.DTO`). The event store gets nil
  (`Dobro.App.DataTransfer.Journal`): the stream still says that the password
  changed and when, and a stream read back has the field nil. So a secret
  belongs to a stateful aggregate; an event-sourced one, whose stream is its
  only state, refuses an event that carries one. It does not print: `inspect/1`
  and a log show `#Dobro.Domain.Secret<withheld>`.

  A command takes a password as a secret too (`field :password, Secret`), so
  it does not print on the way in. GraphQL presents it as a `String` input,
  and refuses it in a result.
  """
  use Dobro.Domain.ValueObject.Singular, type: :string, required: false

  # A field with no secret is nil, and reads as nil.
  def value(nil), do: nil

  defimpl Dobro.App.DataTransfer.Journal do
    def to_journal(_secret), do: nil
  end

  defimpl Inspect do
    def inspect(_secret, _opts), do: "#Dobro.Domain.Secret<withheld>"
  end
end
