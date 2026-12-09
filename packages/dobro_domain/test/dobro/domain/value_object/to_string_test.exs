defmodule Dobro.Domain.ValueObject.ToStringTest do
  use ExUnit.Case, async: true

  alias Dobro.Domain.TestFixtures.{Consent, ElsewhereRef, Ref}

  test "to_string: gives the value object its own string" do
    assert "#{Ref.load!(%{type: "case", id: "c-1"})}" == "case:c-1"
    assert to_string(ElsewhereRef.load!(%{type: "case", id: "c-1"})) == "case/c-1"
  end

  test "without it, the string is the fields, inspected" do
    assert to_string(Consent.load!(%{email: true, post: false})) ==
             ~s(%{post: false, email: true})
  end

  test "a reference that is no function reference fails compilation" do
    assert_raise ArgumentError, ~r/to_string: on a value object must be/, fn ->
      Code.compile_quoted(
        quote do
          defmodule BadRef do
            use Dobro.Domain.ValueObject, to_string: "format"
          end
        end
      )
    end
  end

  test "a bare name the value object does not define fails compilation" do
    assert_raise CompileError, ~r/names .*Missing\.format\/1/, fn ->
      Code.compile_quoted(
        quote do
          defmodule Missing do
            use Dobro.Domain.ValueObject, to_string: :format

            schema do
              field :type, :string
            end
          end
        end
      )
    end
  end
end
