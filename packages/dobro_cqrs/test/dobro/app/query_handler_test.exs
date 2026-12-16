defmodule Dobro.App.QueryHandlerTest do
  use ExUnit.Case, async: true

  alias Dobro.App.ExecutionContext

  defmodule BlockQueries do
    use Dobro.App.QueryDefinition

    defquery Ping do
      payload do: nil
      result :string
    end

    defquery_handler Handler do
      handle Ping, query, _context do
        pipeline(query)
        |> put_result("pong")
        |> finalize(:result)
      end
    end
  end

  test "a handler that declares no query fails to compile" do
    error =
      assert_raise CompileError, fn ->
        Code.compile_string("""
        defmodule Dobro.App.QueryHandlerTest.Empty do
          use Dobro.App.QueryHandler
        end
        """)
      end

    assert Exception.message(error) =~
             "Dobro.App.QueryHandlerTest.Empty handles no query"
  end

  test "a block handler runs through execute/2 and defines no execute/1" do
    {:ok, query} = BlockQueries.Ping.new(%{})

    assert {:ok, "pong"} = BlockQueries.Handler.execute(query, ExecutionContext.new(%{}))
    refute function_exported?(BlockQueries.Handler, :execute, 1)
  end
end
