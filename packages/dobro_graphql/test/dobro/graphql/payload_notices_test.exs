defmodule Dobro.Graphql.PayloadNoticesTest do
  use ExUnit.Case, async: true

  alias Dobro.Graphql.Payload
  alias Dobro.Graphql.Payload.ValidationMessage

  defp resolution(value), do: %Absinthe.Resolution{value: value, errors: [], context: %{}}

  test "a command with notices succeeds with info messages" do
    resolved =
      %{result: nil, events: [], notices: [:projection_pending]}
      |> resolution()
      |> Dobro.Graphql.Schema.build_mutation_payload(nil)
      |> Payload.build_payload(nil)

    assert %Payload{
             successful: true,
             result: nil,
             messages: [
               %ValidationMessage{code: :projection_pending, severity: :info, message: message}
             ]
           } = resolved.value

    assert message =~ "Saved"
  end

  test "a command without notices is a plain success" do
    resolved =
      %{result: %{id: 1}, events: []}
      |> resolution()
      |> Dobro.Graphql.Schema.build_mutation_payload(nil)
      |> Payload.build_payload(nil)

    assert %Payload{successful: true, result: %{id: 1}, messages: []} = resolved.value
  end

  test "a failure is an error-severity message" do
    resolved = Payload.build_payload(%Absinthe.Resolution{errors: [:nope], context: %{}}, nil)

    assert %Payload{successful: false, messages: [%ValidationMessage{severity: :error}]} =
             resolved.value
  end
end
