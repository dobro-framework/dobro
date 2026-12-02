defmodule Dobro.Infra.Data.Query.HelpersTest do
  use ExUnit.Case, async: true

  import Ecto.Query

  alias Dobro.App.Selection
  alias Dobro.Ecto.Test.Schemas.CategorySchema
  alias Dobro.Infra.Data.Query.{Helpers, Spec}
  alias Dobro.Infra.Data.ReadRepo.Context

  test "selection/1 reads from read repo context" do
    selection = %Selection{fields: MapSet.new([:id])}
    context = %Context{selection: selection}

    assert Helpers.selection(context) == selection
  end

  test "apply_preloads/3 skips association when not selected" do
    preloads = [
      %{name: :tenant, schema: Dobro.Ecto.Test.Schemas.TenantSchema, fields: [:id, :name]}
    ]

    query = from(c in CategorySchema)
    selection = %Selection{fields: MapSet.new([:id]), associations: %{}}

    result = Helpers.apply_preloads(query, preloads, selection)

    refute inspect(result) =~ "tenant"
  end

  test "needed_fields/3 includes embedded contract fields selected as associations" do
    spec = %Spec{
      module: __MODULE__,
      type: :one,
      schema: CategorySchema,
      fields: %{
        id: {:column, :office, :id},
        name: {:column, :office, :name},
        address: {:expr, dynamic(true)}
      }
    }

    selection = %Selection{
      fields: MapSet.new([:id, :name]),
      associations: %{address: %Selection{fields: MapSet.new([:address_line1, :town])}}
    }

    assert :address in Helpers.needed_fields(spec, selection, nil)
  end

  test "a preload selects a column the selection tracks as a nested contract" do
    # e.g. a jsonb OneOfBy (`details { ... on CoffinDetails { notes } }`): the
    # selection holds it as an association, but the row holds it in a column.
    preload_spec = %{
      name: :tenant,
      schema: Dobro.Ecto.Test.Schemas.TenantSchema,
      fields: [:id, :name],
      preloads: []
    }

    selection = %Selection{
      fields: MapSet.new([:id]),
      associations: %{
        tenant: %Selection{
          fields: MapSet.new([:id]),
          associations: %{name: %Selection{fields: MapSet.new()}}
        }
      }
    }

    query = Helpers.assoc_preload_query(preload_spec, selection)

    assert inspect(query) =~ "select: [:id, :name]"
  end

  test "a preload read whole (a rest: association) takes every declared field" do
    # Its rows keep their own fields in a container, each its member's: a
    # selection of the members' fields names no column.
    preload_spec = %{
      name: :tenant,
      schema: Dobro.Ecto.Test.Schemas.TenantSchema,
      fields: [:id, :name],
      preloads: [],
      whole: true
    }

    selection = %Selection{
      associations: %{tenant: %Selection{fields: MapSet.new([:id, :size])}}
    }

    query = Helpers.assoc_preload_query(preload_spec, selection)

    assert inspect(query) =~ "select: [:id, :name]"
  end

  test "needed_fields/3 loads all declared fields when selection includes computed fields" do
    spec = %Spec{
      module: __MODULE__,
      type: :list,
      schema: CategorySchema,
      fields: %{
        id: {:column, :user, :id},
        email: {:column, :user, :email},
        invitation_created_at: {:column, :user, :invitation_created_at},
        password_changed_at: {:column, :user, :password_changed_at}
      }
    }

    selection = %Selection{
      fields: MapSet.new([:id, :email, :status])
    }

    needed = Helpers.needed_fields(spec, selection, nil)

    assert :invitation_created_at in needed
    assert :password_changed_at in needed
    refute :status in needed
  end

  test "needed_fields/3 projects only selected fields when selection is covered by spec" do
    spec = %Spec{
      module: __MODULE__,
      type: :list,
      schema: CategorySchema,
      fields: %{
        id: {:column, :user, :id},
        email: {:column, :user, :email},
        invitation_created_at: {:column, :user, :invitation_created_at}
      }
    }

    selection = %Selection{fields: MapSet.new([:id, :email])}

    assert MapSet.new(Helpers.needed_fields(spec, selection, nil)) ==
             MapSet.new([:id, :email])
  end
end
