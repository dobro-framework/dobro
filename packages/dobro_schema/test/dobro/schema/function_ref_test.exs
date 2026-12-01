defmodule Dobro.Schema.FunctionRefTest do
  use ExUnit.Case, async: true

  alias Dobro.Schema.FunctionRef

  defmodule Funs do
    def double(x), do: x * 2
    def add(x, y), do: x + y
  end

  describe "valid?/1" do
    test "accepts :name, {Module, :name} and {Module, :name, args}" do
      assert FunctionRef.valid?(:double)
      assert FunctionRef.valid?({Funs, :double})
      assert FunctionRef.valid?({Funs, :add, [1]})
    end

    test "rejects functions, booleans, nil and other shapes" do
      refute FunctionRef.valid?(&Funs.double/1)
      refute FunctionRef.valid?(fn x -> x end)
      refute FunctionRef.valid?(true)
      refute FunctionRef.valid?(nil)
      refute FunctionRef.valid?({Funs, :add, :not_a_list})
      refute FunctionRef.valid?("double")
    end
  end

  describe "call/4" do
    test "a bare name is a function in the owner module" do
      assert FunctionRef.call(:double, Funs, [2]) == 4
    end

    test "{Module, :name} calls that module" do
      assert FunctionRef.call({Funs, :double}, __MODULE__, [3]) == 6
    end

    test "{Module, :name, args} appends args after the call's own" do
      assert FunctionRef.call({Funs, :add, [10]}, __MODULE__, [1]) == 11
    end

    test "a missing function raises, naming the option, field and arity" do
      error =
        assert_raise ArgumentError, fn ->
          FunctionRef.call({Funs, :missing, [1]}, __MODULE__, [2],
            option: "prepare:",
            field: :fees
          )
        end

      assert error.message =~ "prepare: on field :fees"
      assert error.message =~ "Funs.missing/2"
    end
  end

  test "a malformed reference fails when the schema compiles" do
    error =
      assert_raise ArgumentError, fn ->
        defmodule BadComputed do
          use Dobro.Schema

          schema do
            field :total, :integer, computed: "total"
          end
        end
      end

    assert error.message =~ "computed: on field :total"
  end
end
