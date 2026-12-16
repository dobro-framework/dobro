defmodule Dobro.App.QueryEnrichTest do
  # A query names the records its handler's result refers to by id: its
  # route runs the query's `enrich` declarations on that result, as far as
  # the request selects them, before casting it.
  use ExUnit.Case, async: true

  alias Dobro.App.Auth.{AuthContext, SystemActor, TenantContext}
  alias Dobro.App.{ExecutionContext, Selection}

  defmodule PlaceOption do
    defstruct [:id, :name]
  end

  defmodule PlacesApi do
    def list_place_options(%{ids: ids} = args, context) do
      send(self(), {:places_loaded, args, context})
      {:ok, %{items: Enum.map(ids, &%PlaceOption{id: &1, name: "Place #{&1}"})}}
    end
  end

  defmodule PlacesPort do
    def adapter(_opts \\ []), do: PlacesApi
  end

  # A value object as a handler builds it: a struct whose contract has no
  # field for the option.
  defmodule StoredValues do
    defstruct [:place_id, :note]
  end

  defmodule Contracts do
    use Dobro.Contract

    defcontract Option do
      field :id, :id
      field :name, :string
    end

    defcontract Values do
      field :place_id, :integer
      field :note, :string
      field :place, Option
    end

    # Another kind's values: no place at all.
    defcontract OtherValues do
      field :colour, :string
    end

    defcontract Settings do
      field :current, Values
      field :parent, Values
      field :other, OtherValues
    end
  end

  defmodule Queries do
    use Dobro.App.QueryDefinition

    defquery GetSettings do
      payload do
        field :id, :id
      end

      result Dobro.App.QueryEnrichTest.Contracts.Settings

      enrich [[:current, :parent, :other]],
        key: :place_id,
        into: :place,
        api: {Dobro.App.QueryEnrichTest.PlacesPort, :list_place_options}
    end

    defquery_handler Handler do
      handle GetSettings, _query, _context do
        {:ok,
         %{
           current: %Dobro.App.QueryEnrichTest.StoredValues{place_id: 7, note: "Mine"},
           parent: %{place_id: 8, note: "Theirs"},
           other: %{colour: "Blue"}
         }}
      end
    end
  end

  defmodule SettingsPort do
    use Dobro.Spec.Port
    @callback get_settings(map(), term()) :: {:ok, term()} | {:error, term()}
  end

  defmodule SettingsApi do
    use Dobro.App.Api,
      port: Dobro.App.QueryEnrichTest.SettingsPort,
      context: {Dobro.App.QueryEnrichTest, :settings},
      surfaces: []

    route :get_settings, query: Queries.GetSettings, to: Queries.Handler, policy: :public
  end

  defp request(selection) do
    ExecutionContext.new(
      auth_context: AuthContext.new(actor: SystemActor.new()),
      tenant: TenantContext.new(id: 1),
      selection: selection && Selection.new(selection)
    )
  end

  test "a query declares its enriches" do
    assert [
             %{
               path: [[:current, :parent, :other]],
               key: :place_id,
               into: :place,
               with: {:api, Dobro.App.QueryEnrichTest.PlacesPort, :list_place_options}
             }
           ] = Queries.GetSettings.__enriches__()
  end

  test "names the records under every field a path's step names, in one call, as the system actor" do
    assert {:ok, %Contracts.Settings{} = settings} =
             SettingsApi.get_settings(%{id: 1}, request(nil))

    assert_received {:places_loaded, %{ids: ids}, %ExecutionContext{} = context}
    assert Enum.sort(ids) == [7, 8]
    assert %SystemActor{} = context.auth_context.actor
    assert %TenantContext{id: 1} = context.tenant

    # A struct node keeps the option it was given through the cast.
    assert %Contracts.Values{place_id: 7, note: "Mine", place: %{id: 7, name: "Place 7"}} =
             settings.current

    assert settings.parent.place.name == "Place 8"
    # A node without the key gets nil, which its contract does not declare.
    assert settings.other == %Contracts.OtherValues{colour: "Blue"}
  end

  test "loads only what the request selects" do
    assert {:ok, settings} =
             SettingsApi.get_settings(%{id: 1}, request(current: [:place_id], parent: [:note]))

    refute_received {:places_loaded, _, _}
    assert settings.current.place == nil

    assert {:ok, settings} =
             SettingsApi.get_settings(%{id: 1}, request(current: [:place_id, place: [:name]]))

    assert_received {:places_loaded, _, _}
    assert settings.current.place.name == "Place 7"
  end

  test "a query names records through their owner's api:, never a read repo's query" do
    assert_raise ArgumentError, ~r/from: is a read repo's loader/, fn ->
      Code.compile_quoted(
        quote do
          defmodule Dobro.App.QueryEnrichTest.FromQuery do
            use Dobro.App.QueryDefinition

            defquery Bad do
              payload do
                field :id, :id
              end

              enrich key: :place_id, into: :place, from: {SomeRepo, SomeQuery}
            end
          end
        end
      )
    end
  end
end
