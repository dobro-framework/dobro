defmodule Dobro.Infra.Data.MappingsTest do
  use ExUnit.Case, async: true

  alias Dobro.App.Selection
  alias Dobro.Infra.Data.Mappings

  defmodule LineEntity do
    defstruct [:id, :quantity]
    def value(%__MODULE__{} = line), do: Map.from_struct(line)
  end

  # A polymorphic child: its type is a column, its own fields go in `details`.
  defmodule ProvisionRow do
    use Ecto.Schema

    @primary_key {:id, Ecto.UUID, autogenerate: false}
    schema "provisions" do
      field :plan_id, Ecto.UUID
      field :position, :integer
      field :provision_type, :string
      field :details, :map, default: %{}
    end
  end

  defmodule PlanRow do
    use Ecto.Schema

    @primary_key {:id, Ecto.UUID, autogenerate: false}
    schema "plans" do
      has_many :provisions, ProvisionRow, foreign_key: :plan_id
    end
  end

  describe "normalize/1" do
    test "normalises keyword mappings" do
      assert %{
               fields: %{abbreviation: {:in, :json_attributes}},
               associations: %{role_ids: {:role_links, :role_id}}
             } =
               Mappings.normalize(
                 fields: [abbreviation: {:in, :json_attributes}],
                 associations: [role_ids: {:role_links, :role_id}]
               )
    end
  end

  describe "normalize/1 of quoted mappings" do
    test "reads a tuple of three or more as written in a repo's use" do
      quoted =
        quote do
          [
            fields: [phone: {:in, :json_attributes, :phone_number}],
            associations: [provisions: {:ordered, :provisions, rest: {:in, :details}}]
          ]
        end

      assert %{
               fields: %{phone: {:in, :json_attributes, :phone_number}},
               associations: %{provisions: {:ordered, :provisions, rest: {:in, :details}}}
             } == Mappings.normalize(quoted)
    end
  end

  describe "field mappings" do
    test "reads and writes values inside a container" do
      dto = %{json_attributes: %{abbreviation: "ABC"}}

      assert "ABC" == Mappings.get_field(dto, :abbreviation, {:in, :json_attributes})

      assert %{json_attributes: %{abbreviation: "XYZ", phone_number: "1"}} ==
               dto
               |> Mappings.put_field(:abbreviation, "XYZ", {:in, :json_attributes})
               |> Mappings.put_field(:phone_number, "1", {:in, :json_attributes})
    end

    test "reads and writes renamed columns" do
      assert "Ada" == Mappings.get_field(%{name: "Ada"}, :display_name, :name)
      assert %{name: "Bob"} == Mappings.put_field(%{}, :display_name, "Bob", :name)
    end

    test "reads and writes spread VO columns" do
      spread =
        {:spread, person_id: :next_of_kin_person_id, relationship: :next_of_kin_relationship}

      dto = %{next_of_kin_person_id: 2, next_of_kin_relationship: "Son"}

      assert %{person_id: 2, relationship: "Son"} ==
               Mappings.get_field(dto, :next_of_kin, spread)

      assert nil ==
               Mappings.get_field(
                 %{next_of_kin_person_id: nil, next_of_kin_relationship: nil},
                 :next_of_kin,
                 spread
               )

      assert %{next_of_kin_person_id: 5, next_of_kin_relationship: "Friend"} ==
               Mappings.put_field(
                 %{},
                 :next_of_kin,
                 %{person_id: 5, relationship: "Friend"},
                 spread
               )

      assert %{next_of_kin_person_id: nil, next_of_kin_relationship: nil} ==
               Mappings.put_field(dto, :next_of_kin, nil, spread)
    end

    test "spread put dumps structs via value/1" do
      spread = {:spread, id: :line_id, quantity: :line_qty}
      line = %Dobro.Infra.Data.MappingsTest.LineEntity{id: 9, quantity: 4}

      assert %{line_id: 9, line_qty: 4} ==
               Mappings.put_field(%{}, :line, line, spread)
    end
  end

  describe "to_columns/2" do
    test "looks up each field by the columns a save writes it to" do
      mappings = %{
        subject: {:spread, type: :subject_type, id: :subject_id},
        display_name: :name
      }

      assert Mappings.to_columns(
               %{subject: %{type: "case", id: "c-1"}, display_name: "Call", identifier: "call"},
               mappings
             ) == %{subject_type: "case", subject_id: "c-1", name: "Call", identifier: "call"}
    end

    test "spreads a struct's fields" do
      mappings = %{subject: {:spread, type: :subject_type, id: :subject_id}}

      assert Mappings.to_columns(%{subject: %LineEntity{id: "c-1", quantity: 2}}, %{
               subject: {:spread, id: :subject_id, quantity: :subject_quantity}
             }) == %{subject_id: "c-1", subject_quantity: 2}

      assert Mappings.to_columns(%{id: 1}, mappings) == %{id: 1}
    end

    test "refuses a field kept in a container" do
      assert_raise ArgumentError, ~r/:phone is kept \{:in, :json_attributes\}/, fn ->
        Mappings.to_columns(%{phone: "1"}, %{phone: {:in, :json_attributes}})
      end
    end
  end

  describe "association mappings" do
    test "reads and writes id lists through association rows" do
      dto = %{role_links: [%{role_id: 3}, %{role_id: 4}]}

      assert [3, 4] == Mappings.get_association(dto, {:role_links, :role_id})

      assert %{role_links: [%{role_id: 5}]} ==
               Mappings.put_association(%{}, [5], {:role_links, :role_id})
    end

    test "reads and writes full entity rows through bare-atom associations" do
      dto = %{order_lines: [%{id: 1, quantity: 2, __meta__: :ecto}]}

      assert [%{id: 1, quantity: 2}] == Mappings.get_association(dto, :order_lines)

      entities = [%{id: 1, quantity: 3}, %{id: 2, quantity: 1}]
      assert %{order_lines: ^entities} = Mappings.put_association(%{}, entities, :order_lines)
    end

    test "dumps entity structs via value/1 when present" do
      line = %Dobro.Infra.Data.MappingsTest.LineEntity{id: 9, quantity: 4}

      assert %{order_lines: [%{id: 9, quantity: 4}]} ==
               Mappings.put_association(%{}, [line], :order_lines)
    end

    test "ordered associations stamp position and drop nils" do
      contacts = [
        %{id: nil, person_id: 5, relationship: "Friend"},
        %{id: 10, person_id: 6, relationship: "Colleague"}
      ]

      assert %{
               additional_contacts: [
                 %{person_id: 5, relationship: "Friend", position: 0},
                 %{id: 10, person_id: 6, relationship: "Colleague", position: 1}
               ]
             } == Mappings.put_association(%{}, contacts, {:ordered, :additional_contacts})

      assert %{
               additional_contacts: [
                 %{person_id: 5, relationship: "Friend", sort_order: 0}
               ]
             } ==
               Mappings.put_association(
                 %{},
                 [%{person_id: 5, relationship: "Friend"}],
                 {:ordered, :additional_contacts, :sort_order}
               )

      dto = %{additional_contacts: [%{id: 1, person_id: 5, relationship: "Friend", position: 0}]}

      assert [%{id: 1, person_id: 5, relationship: "Friend", position: 0}] ==
               Mappings.get_association(dto, {:ordered, :additional_contacts})
    end

    test "rest: keeps a child's fields that are no column in its container" do
      provisions = [
        %{id: "p1", provision_type: "coffin", size: 3, notes: nil},
        %{id: "p2", provision_type: "flowers", family_only: true, lines: [%{id: "l1"}]}
      ]

      assert %{
               provisions: [
                 %{id: "p1", provision_type: "coffin", position: 0, details: %{size: 3}},
                 %{
                   id: "p2",
                   provision_type: "flowers",
                   position: 1,
                   details: %{family_only: true, lines: [%{id: "l1"}]}
                 }
               ]
             } ==
               Mappings.put_association(
                 %{},
                 provisions,
                 {:ordered, :provisions, rest: {:in, :details}},
                 PlanRow
               )
    end

    test "rest: reads the container back beside the columns, which win" do
      dto = %{
        provisions: [
          %ProvisionRow{
            id: "p1",
            provision_type: "coffin",
            position: 0,
            details: %{"size" => 3, "id" => "stale"}
          }
        ]
      }

      assert [%{id: "p1", provision_type: "coffin", position: 0, plan_id: nil, size: 3}] ==
               Mappings.get_association(dto, {:ordered, :provisions, rest: {:in, :details}})
    end

    test "rest: needs the parent schema" do
      assert_raise ArgumentError, ~r/needs the parent schema/, fn ->
        Mappings.put_association(
          %{},
          [%{id: "p1"}],
          {:ordered, :provisions, rest: {:in, :details}}
        )
      end
    end

    test "position: as an option, as a third element" do
      assert %{additional_contacts: [%{person_id: 5, sort_order: 0}]} ==
               Mappings.put_association(
                 %{},
                 [%{person_id: 5}],
                 {:ordered, :additional_contacts, position: :sort_order}
               )
    end

    test "treats not-loaded associations as empty" do
      dto = %{role_links: %Ecto.Association.NotLoaded{}}
      assert [] == Mappings.get_association(dto, {:role_links, :role_id})
      assert [] == Mappings.get_association(dto, :role_links)
      assert [] == Mappings.get_association(dto, {:ordered, :role_links})
    end

    test "rest_associations names the associations with rest:" do
      mappings =
        Mappings.normalize(
          associations: [
            provisions: {:ordered, :provisions, rest: {:in, :details}},
            contacts: {:ordered, :additional_contacts, :sort_order},
            lines: :order_lines
          ]
        )

      assert Mappings.rest_associations(mappings) == [:provisions]
    end

    test "preload_names includes bare-atom and ordered associations" do
      mappings =
        Mappings.normalize(
          associations: [
            role_ids: {:role_links, :role_id},
            lines: :order_lines,
            contacts: {:ordered, :additional_contacts}
          ]
        )

      assert Enum.sort(Mappings.preload_names(mappings)) == [
               :additional_contacts,
               :order_lines,
               :role_links
             ]
    end
  end

  describe "apply_to_result/2" do
    test "projects association id lists onto the result" do
      mappings =
        Mappings.normalize(associations: [role_ids: {:role_links, :role_id}])

      result = %{id: 1, role_links: [%{role_id: 3}]}

      assert %{id: 1, role_links: [%{role_id: 3}], role_ids: [3]} ==
               Mappings.apply_to_result(result, mappings)
    end

    test "skips bare-atom and ordered entity associations" do
      mappings =
        Mappings.normalize(
          associations: [
            lines: :order_lines,
            contacts: {:ordered, :additional_contacts}
          ]
        )

      result = %{id: 1, order_lines: [%{id: 2}], additional_contacts: [%{id: 3}]}

      assert result == Mappings.apply_to_result(result, mappings)
    end

    test "reads an ordered child's rest: fields back beside its columns" do
      mappings =
        Mappings.normalize(
          associations: [provisions: {:ordered, :provisions, rest: {:in, :details}}]
        )

      result = %{
        id: 1,
        provisions: [%{id: "p1", provision_type: "coffin", details: %{"size" => 3}}]
      }

      assert %{id: 1, provisions: [%{id: "p1", provision_type: "coffin", size: 3}]} ==
               Mappings.apply_to_result(result, mappings)

      unloaded = %{id: 1}
      assert unloaded == Mappings.apply_to_result(unloaded, mappings)
    end
  end

  describe "association_selected?/3" do
    test "is selected when the mapped domain field is requested" do
      mappings = Mappings.normalize(associations: [role_ids: {:role_links, :role_id}])
      selection = %Selection{fields: MapSet.new([:id, :role_ids]), associations: %{}}

      assert Mappings.association_selected?(:role_links, selection, mappings)

      refute Mappings.association_selected?(
               :role_links,
               %{selection | fields: MapSet.new([:id])},
               mappings
             )
    end

    test "is selected for bare-atom association domain fields" do
      mappings = Mappings.normalize(associations: [lines: :order_lines])
      selection = %Selection{fields: MapSet.new([:lines]), associations: %{}}

      assert Mappings.association_selected?(:order_lines, selection, mappings)
    end
  end
end
