defmodule Dobro.Contract.FieldTypesTest do
  use ExUnit.Case, async: true

  defmodule Contracts do
    use Dobro.Contract

    defcontract Relation do
      field :person_id, :id
    end

    defcontract Account do
      # A short name for a contract defined above.
      field :next_of_kin, Relation
      field :others, list_of(non_null(Relation))
      # A contract defined further down, in full.
      field :note, Dobro.Contract.FieldTypesTest.Contracts.Note
    end

    defcontract Note do
      field :text, :string
    end
  end

  test "a short name names a contract defined above, and a full name one below" do
    assert {Contracts.Relation, []} = Contracts.Account.__schema__(:next_of_kin)
    assert {Contracts.Note, []} = Contracts.Account.__schema__(:note)
  end

  test "a short name for a contract defined further down fails the build" do
    error =
      assert_raise CompileError, fn ->
        Code.compile_string("""
        defmodule Dobro.Contract.FieldTypesTest.Forward do
          use Dobro.Contract

          defcontract Early do
            field :later, list_of(Later)
          end

          defcontract Later do
            field :text, :string
          end
        end
        """)
      end

    assert error.description =~ "Dobro.Contract.FieldTypesTest.Forward.Early's :later names Later"
    assert error.description =~ "name one defined further down in full"
  end
end
