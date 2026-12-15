defmodule Dobro.Infra.Data.Query.EnrichTest do
  # Dobro.App.Enrich as a read repo runs it (its context), with its from: loader.
  use ExUnit.Case, async: true

  alias Dobro.App.Selection
  alias Dobro.App.Enrich
  alias Dobro.Infra.Data.ReadRepo.Context

  defmodule Loader do
    def load(ids, context) do
      send(self(), {:loaded, ids, context})

      Map.new(ids, fn id ->
        {id, %{id: id, name: "Name #{id}"}}
      end)
    end
  end

  @enriches [
    %{path: [:next_of_kin], key: :person_id, into: :person, with: {Loader, :load}},
    %{path: [:additional_contacts], key: :person_id, into: :person, with: {Loader, :load}},
    %{
      path: [:coverage],
      key: :purchaser_person_id,
      into: :purchaser_person,
      with: {Loader, :load}
    },
    %{path: [:coverage], key: :covered_person_id, into: :covered_person, with: {Loader, :load}}
  ]

  test "batches keys across paths and stitches into maps and lists" do
    row = %{
      next_of_kin: %{"person_id" => 1, "relationship" => "Son"},
      additional_contacts: [
        %{person_id: 2, relationship: "Friend"},
        %{person_id: 1, relationship: "Also"}
      ],
      coverage: %{purchaser_person_id: 3, covered_person_id: 4}
    }

    context = Context.new([])
    enriched = Enrich.run(row, @enriches, context)

    assert_received {:loaded, ids, ^context}
    assert Enum.sort(ids) == [1, 2, 3, 4]

    assert enriched.next_of_kin == %{
             person_id: 1,
             relationship: "Son",
             person: %{id: 1, name: "Name 1"}
           }

    assert enriched.additional_contacts == [
             %{person_id: 2, relationship: "Friend", person: %{id: 2, name: "Name 2"}},
             %{person_id: 1, relationship: "Also", person: %{id: 1, name: "Name 1"}}
           ]

    assert enriched.coverage.purchaser_person == %{id: 3, name: "Name 3"}
    assert enriched.coverage.covered_person == %{id: 4, name: "Name 4"}
  end

  test "batches across list page items" do
    page = %{
      items: [
        %{
          next_of_kin: %{person_id: 10, relationship: "A"},
          additional_contacts: [],
          coverage: %{}
        },
        %{
          next_of_kin: %{person_id: 11, relationship: "B"},
          additional_contacts: [],
          coverage: %{}
        }
      ],
      meta: %{}
    }

    enriched = Enrich.run(page, Enum.take(@enriches, 1), Context.new([]))

    assert_received {:loaded, ids, _}
    assert Enum.sort(ids) == [10, 11]
    assert hd(enriched.items).next_of_kin.person.id == 10
    assert List.last(enriched.items).next_of_kin.person.id == 11
  end

  test "skips enrich when nested into is not selected" do
    selection = %Selection{
      associations: %{
        next_of_kin: %Selection{fields: MapSet.new([:person_id, :relationship])}
      }
    }

    row = %{
      next_of_kin: %{person_id: 1, relationship: "Son"},
      additional_contacts: [],
      coverage: %{}
    }

    enriched =
      Enrich.run(row, Enum.take(@enriches, 1), Context.new(selection: selection))

    refute_received {:loaded, _, _}
    refute Map.has_key?(enriched.next_of_kin, :person)
  end

  test "runs enrich when into association is selected" do
    selection = %Selection{
      associations: %{
        next_of_kin: %Selection{
          fields: MapSet.new([:person_id]),
          associations: %{person: %Selection{fields: MapSet.new([:id, :name])}}
        }
      }
    }

    row = %{
      next_of_kin: %{person_id: 9, relationship: "X"},
      additional_contacts: [],
      coverage: %{}
    }

    enriched =
      Enrich.run(row, Enum.take(@enriches, 1), Context.new(selection: selection))

    assert_received {:loaded, [9], _}
    assert enriched.next_of_kin.person.name == "Name 9"
  end

  test "runs enrich for list_of fields when parent field is selected" do
    selection = %Selection{fields: MapSet.new([:additional_contacts])}

    row = %{
      next_of_kin: nil,
      additional_contacts: [%{person_id: 5, relationship: "Pal"}],
      coverage: %{}
    }

    enriched =
      Enrich.run(row, Enum.slice(@enriches, 1, 1), Context.new(selection: selection))

    assert_received {:loaded, [5], _}
    assert hd(enriched.additional_contacts).person.id == 5
  end

  defmodule FakeQuery do
  end

  defmodule FakeRepo do
    def run(FakeQuery, %{ids: ids}, context, opts) do
      send(self(), {:query_loaded, ids, context})
      send(self(), {:query_opts, opts})

      {:ok,
       %{
         items:
           Enum.map(ids, fn id ->
             %{id: id, name: "Q#{id}", postcode: "P#{id}"}
           end)
       }}
    end
  end

  test "from-style query loader indexes list items by id" do
    enriches = [
      %{
        path: [:next_of_kin],
        key: :person_id,
        into: :person,
        with: {:mfa, Dobro.Infra.Data.Query.Enrich, :load_query, [FakeRepo, FakeQuery]}
      }
    ]

    context = Context.new([])
    row = %{next_of_kin: %{person_id: 7, relationship: "Friend"}}

    enriched = Enrich.run(row, enriches, context)

    assert_received {:query_loaded, [7], ^context}
    assert enriched.next_of_kin.person == %{id: 7, name: "Q7", postcode: "P7"}
  end

  test "a query loader is called as a loader: no count, and not the read's selection" do
    enriches = [
      %{
        path: [:next_of_kin],
        key: :person_id,
        into: :person,
        with: {:mfa, Dobro.Infra.Data.Query.Enrich, :load_query, [FakeRepo, FakeQuery]}
      }
    ]

    # The read selects only a few root fields, which the loader's query
    # would otherwise narrow its own fields to.
    selection = %Selection{
      fields: MapSet.new([:id, :name]),
      associations: %{
        next_of_kin: %Selection{associations: %{person: %Selection{fields: MapSet.new([:id])}}}
      }
    }

    row = %{next_of_kin: %{person_id: 7}}
    Enrich.run(row, enriches, Context.new(selection: selection))

    assert_received {:query_loaded, [7], %Context{selection: nil}}
    assert_received {:query_opts, [count: :skip]}
  end

  defmodule FakeOption do
    defstruct [:id, :name]
  end

  defmodule FakeApi do
    def list_person_options(%{ids: ids} = args, context) do
      send(self(), {:api_loaded, args, context})
      {:ok, %{meta: %{}, items: Enum.map(ids, &%FakeOption{id: &1, name: "A#{&1}"})}}
    end
  end

  defmodule FakePort do
    def adapter(_opts \\ []), do: FakeApi
  end

  describe "an api loader" do
    test "calls the owner's route through its port, as the system actor in the read's tenant" do
      enriches = [
        %{
          path: [:next_of_kin],
          key: :person_id,
          into: :person,
          with: {:api, FakePort, :list_person_options}
        }
      ]

      tenant = Dobro.App.Auth.TenantContext.new(id: 1)
      row = %{next_of_kin: %{person_id: 7}}

      enriched = Enrich.run(row, enriches, Context.new(tenant: tenant))

      assert_received {:api_loaded, %{ids: [7]}, %Dobro.App.ExecutionContext{} = context}
      assert context.tenant == tenant
      assert %Dobro.App.Auth.SystemActor{} = context.auth_context.actor
      assert context.selection == nil

      # The contract's struct, as a plain map.
      assert enriched.next_of_kin.person == %{id: 7, name: "A7"}
    end

    test "names nothing when the route fails" do
      defmodule FailingApi do
        def list_person_options(_args, _context), do: {:error, :not_authorized}
      end

      defmodule FailingPort do
        def adapter(_opts \\ []), do: FailingApi
      end

      enriches = [
        %{
          path: [],
          key: :person_id,
          into: :person,
          with: {:api, FailingPort, :list_person_options}
        }
      ]

      assert Enrich.run(%{person_id: 7}, enriches, Context.new([])) == %{
               person_id: 7,
               person: nil
             }
    end
  end

  describe "a key on the read's own row (path [])" do
    @root [%{path: [], key: :branch_id, into: :branch, with: {Loader, :load}}]

    test "names the row, and each row of a page in one load" do
      assert %{branch_id: 5, branch: %{id: 5, name: "Name 5"}} =
               Enrich.run(%{branch_id: 5}, @root, Context.new([]))

      assert_received {:loaded, [5], _}

      page = %{items: [%{branch_id: 1}, %{branch_id: 2}, %{branch_id: nil}], meta: %{}}
      enriched = Enrich.run(page, @root, Context.new([]))

      assert_received {:loaded, ids, _}
      assert Enum.sort(ids) == [1, 2]
      assert [%{branch: %{id: 1}}, %{branch: %{id: 2}}, third] = enriched.items
      refute Map.get(third, :branch)
    end

    test "loads nothing unless the read selects it" do
      unselected = %Selection{fields: MapSet.new([:branch_id])}
      row = Enrich.run(%{branch_id: 5}, @root, Context.new(selection: unselected))
      refute_received {:loaded, _, _}
      refute Map.has_key?(row, :branch)

      selected = %Selection{
        fields: MapSet.new([:branch_id]),
        associations: %{branch: %Selection{fields: MapSet.new([:id, :name])}}
      }

      Enrich.run(%{branch_id: 5}, @root, Context.new(selection: selected))
      assert_received {:loaded, [5], _}
    end
  end

  describe "paths" do
    @place %{path: [:provisions, :points], key: :place_id, into: :place, with: {Loader, :load}}

    test "walk lists anywhere along them" do
      row = %{
        provisions: [
          %{"points" => [%{"place_id" => 1}, %{"place_id" => 2}]},
          %{line: %{amount: %{}}},
          %{"points" => [%{"place_id" => 1}]}
        ]
      }

      enriched = Enrich.run(row, [@place], Context.new([]))

      assert_received {:loaded, ids, _}
      assert Enum.sort(ids) == [1, 2]

      assert [%{points: [first, second]}, %{line: _} = untouched, %{points: [third]}] =
               enriched.provisions

      assert first.place.name == "Name 1"
      assert second.place.name == "Name 2"
      assert third.place.name == "Name 1"
      refute Map.has_key?(untouched, :points)
    end

    test "a step naming several fields reaches the nodes under any of them" do
      product = %{
        path: [:provisions, [:line, :lines], :amount],
        key: :product_service_id,
        into: :product_service,
        with: {Loader, :load}
      }

      row = %{
        provisions: [
          %{line: %{"amount" => %{"product_service_id" => 5}}},
          %{lines: [%{amount: %{product_service_id: 6}}, %{amount: %{product_service_id: nil}}]},
          %{line: nil}
        ]
      }

      # Only one member's field selects the option: the loader still runs.
      selection = %Selection{
        associations: %{
          provisions: %Selection{
            associations: %{
              lines: %Selection{
                associations: %{
                  amount: %Selection{associations: %{product_service: %Selection{}}}
                }
              }
            }
          }
        }
      }

      enriched = Enrich.run(row, [product], Context.new(selection: selection))

      assert_received {:loaded, ids, _}
      assert Enum.sort(ids) == [5, 6]

      assert [%{line: one}, %{lines: [two, none]}, %{line: nil}] = enriched.provisions
      assert one.amount.product_service.id == 5
      assert two.amount.product_service.id == 6
      assert none.amount.product_service == nil
    end

    test "skip when no step the path names is selected" do
      selection = %Selection{
        associations: %{provisions: %Selection{fields: MapSet.new([:id])}}
      }

      row = %{provisions: [%{points: [%{place_id: 1}]}]}
      Enrich.run(row, [@place], Context.new(selection: selection))

      refute_received {:loaded, _, _}
    end
  end

  test "a key holding a list of ids gets the list of their values, in order" do
    musicians = %{
      path: [:provisions],
      key: :musician_person_ids,
      into: :musicians,
      with: {:mfa, Dobro.Infra.Data.Query.Enrich, :load_query, [FakeRepo, FakeQuery]}
    }

    row = %{provisions: [%{musician_person_ids: [3, 1]}, %{musician_person_ids: [1]}, %{}]}

    enriched = Enrich.run(row, [musicians], Context.new([]))

    assert_received {:query_loaded, ids, _}
    assert Enum.sort(ids) == [1, 3]

    assert [%{musicians: [three, one]}, %{musicians: [one_again]}, %{musicians: nil}] =
             enriched.provisions

    assert {three.id, one.id, one_again.id} == {3, 1, 1}
  end

  test "reaches a rest: association's own fields once mapped, as the runner orders it" do
    mappings =
      Dobro.Infra.Data.Mappings.normalize(
        associations: [provisions: {:ordered, :provisions, rest: {:in, :details}}]
      )

    # A provision row as read: its own fields in its `details` jsonb.
    row = %{
      id: 1,
      provisions: [
        %{
          id: "p1",
          provision_type: "coffin",
          details: %{"coffin" => %{"amount" => %{"product_service_id" => 8}}}
        }
      ]
    }

    product = %{
      path: [:provisions, [:coffin, :accessories], :amount],
      key: :product_service_id,
      into: :product_service,
      with: {Loader, :load}
    }

    # The selection names the result's fields, not the `details` container.
    selection = %Selection{
      associations: %{
        provisions: %Selection{
          associations: %{
            coffin: %Selection{
              associations: %{amount: %Selection{associations: %{product_service: %Selection{}}}}
            }
          }
        }
      }
    }

    enriched =
      row
      |> Dobro.Infra.Data.Mappings.apply_to_result(mappings)
      |> Enrich.run([product], Context.new(selection: selection))

    assert_received {:loaded, [8], _}
    assert [%{coffin: %{amount: %{product_service: %{id: 8}}}}] = enriched.provisions
  end

  defmodule Partial do
    def load(ids, _context), do: ids |> Enum.reject(&(&1 == 99)) |> Map.new(&{&1, %{id: &1}})
  end

  test "a list key leaves out ids that have no value" do
    enrich = %{path: [:row], key: :ids, into: :people, with: {Partial, :load}}
    enriched = Enrich.run(%{row: %{ids: [2, 99, 1]}}, [enrich], Context.new([]))

    assert enriched.row.people == [%{id: 2}, %{id: 1}]
  end
end
