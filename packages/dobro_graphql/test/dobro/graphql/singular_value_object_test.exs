defmodule Dobro.Graphql.SingularValueObjectTest do
  use ExUnit.Case, async: true

  # A single-value value object is projected as its value's type, and a
  # secret only ever as an input.
  defmodule EmailAddress do
    use Dobro.Domain.ValueObject.Singular, type: :string
  end

  defmodule Contact do
    use Dobro.Schema

    schema do
      field(:email, Dobro.Graphql.SingularValueObjectTest.EmailAddress, required: true)
    end
  end

  defmodule SignIn do
    use Dobro.Schema

    schema do
      field(:username, :string, required: true)
      field(:password, Dobro.Domain.Secret, required: true)
    end
  end

  defmodule SharedTypes do
    use Dobro.Graphql.Schema,
      types: [
        Dobro.Graphql.SingularValueObjectTest.Contact,
        {Dobro.Graphql.SingularValueObjectTest.SignIn, :input}
      ]
  end

  defmodule Schema do
    use Absinthe.Schema
    use Dobro.Graphql.Schema.Root, modules: [SharedTypes]

    query do
      field :health, :string do
        resolve(fn _, _ -> {:ok, "ok"} end)
      end
    end
  end

  test "a single-value value object is its value's type, as a result and as an input" do
    assert %Absinthe.Type.Object{
             fields: %{email: %{type: %Absinthe.Type.NonNull{of_type: :string}}}
           } = Schema.__absinthe_type__(:contact)

    assert %Absinthe.Type.InputObject{
             fields: %{email: %{type: %Absinthe.Type.NonNull{of_type: :string}}}
           } = Schema.__absinthe_type__(:contact_input)
  end

  test "a secret is a String as an input" do
    assert %Absinthe.Type.InputObject{
             fields: %{password: %{type: %Absinthe.Type.NonNull{of_type: :string}}}
           } = Schema.__absinthe_type__(:sign_in_input)
  end

  test "a secret in a result does not compile" do
    assert_raise ArgumentError, ~r/never given in a result/, fn ->
      Dobro.Graphql.Schema.type_from_schema(__MODULE__, Dobro.Domain.Secret, %{}, :result)
    end
  end

  test "an input string is cast to the value object" do
    assert {:ok, %{password: %Dobro.Domain.Secret{} = password}} =
             Dobro.Pipeline.new(
               state: %{value: %{}},
               input: %{username: "ada", password: "hunter22"},
               config: %{schema_module: SignIn}
             )
             |> Dobro.State.assign_all()
             |> Dobro.Pipeline.finalize(:value)

    assert Dobro.Domain.Secret.value(password) == "hunter22"
  end
end
