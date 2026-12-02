defmodule Dobro.Domain.EntityOneOfTest do
  use ExUnit.Case, async: true

  import Dobro.Schema.OneOf, only: [defoneof: 3]

  alias Dobro.App.DataTransfer.DTO
  alias Dobro.Schema.DomainValue

  @line_id "00000000-0000-7000-8000-000000000001"
  @coffin_id "00000000-0000-7000-8000-000000000002"
  @flowers_id "00000000-0000-7000-8000-000000000003"

  defmodule AmountLine do
    use Dobro.Domain.Entity

    schema do
      field :id, :uuid
      field :value, :integer, required: true
    end
  end

  # Each member fixes its own type, so its input need not name it.
  defmodule CoffinProvision do
    use Dobro.Domain.Entity

    schema do
      field :id, :uuid
      field :provision_type, :string, default: "coffin"
      field :coffin, AmountLine
      field :notes, :string
    end
  end

  defmodule FlowersProvision do
    use Dobro.Domain.Entity

    schema do
      field :id, :uuid
      field :provision_type, :string, default: "flowers"
      field :family_only, :boolean
      field :lines, list_of(AmountLine), default: []
      field :notes, :string
    end

    definvariant family_only_set(%{family_only: nil}), do: {:error, :family_only_required}
    definvariant family_only_set(_), do: :ok
  end

  defoneof Provision,
    types: [CoffinProvision, FlowersProvision],
    shared: [:id, :provision_type, :notes] do
    def discr(%{provision_type: type}), do: by_type(type)
    def discr(%{"provision_type" => type}), do: by_type(type)
    def discr(_), do: nil

    defp by_type("coffin"), do: CoffinProvision
    defp by_type("flowers"), do: FlowersProvision
    defp by_type(_), do: nil
  end

  defmodule Plan do
    use Dobro.Domain.Entity

    schema do
      field :id, :uuid
      field :provisions, list_of(Provision), default: []
    end
  end

  describe "cast" do
    test "a keyed member is built as that entity, with its own type" do
      assert {:ok, %Plan{provisions: [coffin, flowers]}} =
               Plan.new(%{
                 provisions: [
                   %{coffin_provision: %{id: @coffin_id, coffin: %{id: @line_id, value: 10}}},
                   %{"flowers_provision" => %{"family_only" => true, "notes" => "Lilies"}}
                 ]
               })

      assert %CoffinProvision{
               id: @coffin_id,
               provision_type: "coffin",
               coffin: %AmountLine{id: @line_id, value: 10}
             } = coffin

      assert %FlowersProvision{provision_type: "flowers", family_only: true, notes: "Lilies"} =
               flowers
    end

    test "a member's invariants run" do
      assert {:error, errors} = Plan.new(%{provisions: [%{flowers_provision: %{}}]})
      assert Enum.any?(List.wrap(errors), &(&1.reason == :family_only_required))
    end

    test "a member struct is kept as its member" do
      {:ok, coffin} = CoffinProvision.new(%{id: @coffin_id})
      assert {:ok, %Plan{provisions: [^coffin]}} = Plan.new(%{provisions: [coffin]})
    end
  end

  describe "load and dump" do
    test "a member loads from stored JSON by its type, with its child entities" do
      stored = [
        %{
          "id" => @flowers_id,
          "provision_type" => "flowers",
          "family_only" => false,
          "lines" => [%{"id" => @line_id, "value" => 7}],
          "notes" => nil
        }
      ]

      assert {:ok, [%FlowersProvision{} = flowers]} =
               DomainValue.load(stored, Dobro.Schema.ListOf.new(Provision))

      assert flowers.id == @flowers_id
      assert flowers.family_only == false
      assert [%AmountLine{id: @line_id, value: 7}] = flowers.lines
    end

    test "a member dumps to plain maps that load back as it" do
      {:ok, plan} =
        Plan.new(%{
          provisions: [
            %{flowers_provision: %{id: @flowers_id, family_only: true, lines: [%{value: 3}]}}
          ]
        })

      dumped = DTO.to_dto(plan.provisions)

      assert [%{provision_type: "flowers", lines: [%{value: 3}]} = row] = dumped
      refute is_struct(row)

      assert {:ok, plan.provisions} ==
               DomainValue.load(dumped, Dobro.Schema.ListOf.new(Provision))
    end
  end
end
