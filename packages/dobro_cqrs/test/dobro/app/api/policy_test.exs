defmodule Dobro.App.Api.PolicyTest do
  use ExUnit.Case, async: true

  alias Dobro.App.Api.Policy

  describe "normalize!/2" do
    test "a single policy becomes a list of action names" do
      assert Policy.normalize!([policy: :manage], :r) == ["manage"]
    end

    test "a list keeps its order and drops duplicates" do
      assert Policy.normalize!([policy: [:read, :manage, :read]], :r) == ["read", "manage"]
    end

    test "subgroup actions are allowed" do
      assert Policy.normalize!([policy: :"categories/read"], :r) == ["categories/read"]
    end

    test "special policies stand alone" do
      assert Policy.normalize!([policy: :public], :r) == :public
      assert Policy.normalize!([policy: [:authenticated]], :r) == :authenticated
    end

    test "special policies cannot be combined" do
      assert_raise ArgumentError, ~r/cannot be combined/, fn ->
        Policy.normalize!([policy: [:public, :read]], :r)
      end
    end

    test "a route must declare a policy" do
      assert_raise ArgumentError, ~r/must declare/, fn -> Policy.normalize!([], :r) end
    end

    test "policies: is not an option" do
      assert_raise ArgumentError, ~r/`policies:` is not an option/, fn ->
        Policy.normalize!([policies: [:read, :manage]], :r)
      end
    end

    test "actions cannot collide with Rails actions or wildcards" do
      for bad <- [:show?, :*, :"categories/*", :""] do
        assert_raise ArgumentError, ~r/invalid action/, fn ->
          Policy.normalize!([policy: bad], :r)
        end
      end
    end

    test "an empty list is rejected" do
      assert_raise ArgumentError, ~r/empty/, fn -> Policy.normalize!([policy: []], :r) end
    end
  end

  describe "namespace/1" do
    test "uses the context's namespace" do
      assert Policy.namespace({Some.Context, :tenants}) == "tenants"
    end

    test "falls back to the module name after its root" do
      assert Policy.namespace(MyApp.FuneralPlanning) == "funeralplanning"
    end
  end
end
