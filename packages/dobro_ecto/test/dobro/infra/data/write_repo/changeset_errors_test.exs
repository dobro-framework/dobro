defmodule Dobro.Infra.Data.WriteRepoChangesetErrorsTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset

  alias Dobro.Infra.Data.WriteRepo

  defmodule Line do
    use Ecto.Schema

    embedded_schema do
      field :amount, :integer
    end

    def changeset(line, attrs), do: line |> cast(attrs, [:amount]) |> validate_required([:amount])
  end

  defmodule Order do
    use Ecto.Schema

    embedded_schema do
      embeds_many :lines, Line
    end
  end

  defp changeset(attrs) do
    {%{}, %{name: :string, password: :string}}
    |> cast(attrs, [:name, :password])
    |> validate_required([:name])
    |> validate_length(:password, min: 6)
  end

  test "turns changeset errors into field errors, interpolating counts" do
    errors = WriteRepo.changeset_errors(changeset(%{password: "abc"}))

    assert %Dobro.Error{reason: :invalid, path: :name, description: "can't be blank"} in errors

    assert %Dobro.Error{
             reason: :invalid,
             path: :password,
             description: "should be at least 6 character(s)"
           } in errors
  end

  test "never carries the submitted values" do
    errors = WriteRepo.changeset_errors(changeset(%{password: "s3c"}))

    refute inspect(errors) =~ "s3c"
  end

  test "a child's errors are the child field's, not a crash" do
    errors =
      %Order{}
      |> cast(%{lines: [%{amount: nil}]}, [])
      |> cast_embed(:lines, with: &Line.changeset/2)
      |> WriteRepo.changeset_errors()

    assert [%Dobro.Error{reason: :invalid, path: :lines}] = errors
  end
end
