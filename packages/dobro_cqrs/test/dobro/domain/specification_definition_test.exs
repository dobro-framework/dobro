defmodule Dobro.Domain.SpecificationDefinitionTest do
  # In dobro_cqrs because a specification uses Dobro.Spec.Consumer, which
  # dobro_domain does not depend on.
  use ExUnit.Case, async: true

  defmodule Specifications do
    use Dobro.Domain.SpecificationDefinition

    defspecification NameMustBeSet,
      reason: :name_missing,
      description: "Name must be set",
      path: [:name] do
      @moduledoc "A contract must carry a name."

      def satisfied_by?(%{contract: %{name: name}}), do: name not in [nil, ""]
    end

    defspecification AlwaysHolds do
      def satisfied_by?(_ctx), do: true
    end
  end

  alias __MODULE__.Specifications.{AlwaysHolds, NameMustBeSet}

  test "defines a specification module with the options it is given" do
    assert Dobro.Domain.Specification in behaviours(NameMustBeSet)
    assert NameMustBeSet.reason() == :name_missing
    assert NameMustBeSet.description() == "Name must be set"
    assert NameMustBeSet.path() == [:name]
  end

  test "runs the block as the module's body" do
    assert NameMustBeSet.satisfied_by?(%{contract: %{name: "Ada"}})
    refute NameMustBeSet.satisfied_by?(%{contract: %{name: ""}})
  end

  test "takes the specification's defaults without options" do
    assert AlwaysHolds.satisfied_by?(%{})
    assert AlwaysHolds.reason() == :specification_failed
    assert AlwaysHolds.description() == nil
    assert AlwaysHolds.path() == nil
  end

  defp behaviours(module) do
    module.module_info(:attributes) |> Keyword.get_values(:behaviour) |> List.flatten()
  end
end
