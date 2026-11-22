defmodule Dobro.App.Api.MiddlewareTest do
  use ExUnit.Case, async: false

  alias Dobro.App.Api.Middleware.{Auth, Logger, Tenant}
  alias Dobro.App.Api.Pipeline
  alias Dobro.App.Api.Pipeline.PipelineContext
  alias Dobro.App.Auth.{AuthContext, SystemActor}
  alias Dobro.App.ExecutionContext

  defmodule GrantsRead do
    @behaviour Dobro.App.Authorizer

    @impl true
    def authorize(actor, resource, actions, _context) do
      send(self(), {:authorize, actor.id, resource, actions})

      if "read" in actions,
        do: :ok,
        else: {:error, Dobro.App.Authorizer.forbidden(resource, actions)}
    end
  end

  setup do
    previous = Application.get_env(:dobro_cqrs, :api_middleware)
    previous_authorizer = Application.get_env(:dobro_cqrs, :authorizer)

    on_exit(fn ->
      restore(:api_middleware, previous)
      restore(:authorizer, previous_authorizer)
    end)

    :ok
  end

  defp restore(key, nil), do: Application.delete_env(:dobro_cqrs, key)
  defp restore(key, value), do: Application.put_env(:dobro_cqrs, key, value)

  defp pipeline_context(attrs) do
    PipelineContext.new(
      Map.merge(
        %{
          name: {__MODULE__, :example},
          type: :query,
          policy: ["read"],
          resource: "examples",
          middleware: [],
          args: %{},
          run: fn -> {:ok, :ran} end
        },
        attrs
      )
    )
  end

  defp exec_ctx(actor) do
    ExecutionContext.new(auth_context: AuthContext.new(actor: actor))
  end

  describe "Auth" do
    test "allows public policy without an actor" do
      pc = pipeline_context(%{policy: :public, middleware: [Auth]})
      assert {:ok, :ran} = Pipeline.execute(pc, exec_ctx(nil))
    end

    test "allows SystemActor" do
      pc = pipeline_context(%{middleware: [Auth]})
      assert {:ok, :ran} = Pipeline.execute(pc, exec_ctx(SystemActor.new()))
    end

    test "allows actor with integer id" do
      pc = pipeline_context(%{middleware: [Auth]})
      assert {:ok, :ran} = Pipeline.execute(pc, exec_ctx(%{id: 1, type: "user"}))
    end

    test "asks the authorizer with the route's resource and actions" do
      Application.put_env(:dobro_cqrs, :authorizer, GrantsRead)
      pc = pipeline_context(%{middleware: [Auth], policy: ["manage", "read"]})

      assert {:ok, :ran} = Pipeline.execute(pc, exec_ctx(%{id: 7, type: "user"}))
      assert_received {:authorize, 7, "examples", ["manage", "read"]}
    end

    test "returns the authorizer's forbidden error" do
      Application.put_env(:dobro_cqrs, :authorizer, GrantsRead)
      pc = pipeline_context(%{middleware: [Auth], policy: ["manage"]})

      assert {:error, %Dobro.Error{reason: :forbidden}} =
               Pipeline.execute(pc, exec_ctx(%{id: 7, type: "user"}))
    end

    test "authenticated routes skip the authorizer" do
      Application.put_env(:dobro_cqrs, :authorizer, GrantsRead)
      pc = pipeline_context(%{middleware: [Auth], policy: :authenticated})

      assert {:ok, :ran} = Pipeline.execute(pc, exec_ctx(%{id: 7, type: "user"}))
      refute_received {:authorize, _, _, _}
    end

    test "authenticated routes still need an actor" do
      pc = pipeline_context(%{middleware: [Auth], policy: :authenticated})

      assert {:error, %Dobro.Error{reason: :not_authorized}} =
               Pipeline.execute(pc, exec_ctx(nil))
    end

    test "SystemActor skips the authorizer" do
      Application.put_env(:dobro_cqrs, :authorizer, GrantsRead)
      pc = pipeline_context(%{middleware: [Auth], policy: ["manage"]})

      assert {:ok, :ran} = Pipeline.execute(pc, exec_ctx(SystemActor.new()))
    end

    test "routes called inside an authorized route only need the actor" do
      Application.put_env(:dobro_cqrs, :authorizer, GrantsRead)
      inner = pipeline_context(%{middleware: [Auth], policy: ["manage"]})

      outer =
        pipeline_context(%{
          middleware: [Auth],
          policy: ["read"],
          run: fn -> Pipeline.execute(inner, exec_ctx(%{id: 7, type: "user"})) end
        })

      assert {:ok, :ran} = Pipeline.execute(outer, exec_ctx(%{id: 7, type: "user"}))
      assert_received {:authorize, 7, "examples", ["read"]}
      refute_received {:authorize, 7, "examples", ["manage"]}

      # The next entry route is judged again.
      assert {:error, %Dobro.Error{reason: :forbidden}} =
               Pipeline.execute(inner, exec_ctx(%{id: 7, type: "user"}))
    end

    test "an authenticated-only route does not unlock the routes it calls" do
      Application.put_env(:dobro_cqrs, :authorizer, GrantsRead)
      inner = pipeline_context(%{middleware: [Auth], policy: ["manage"]})

      outer =
        pipeline_context(%{
          middleware: [Auth],
          policy: :authenticated,
          run: fn -> Pipeline.execute(inner, exec_ctx(%{id: 7, type: "user"})) end
        })

      assert {:error, %Dobro.Error{reason: :forbidden}} =
               Pipeline.execute(outer, exec_ctx(%{id: 7, type: "user"}))
    end

    test "a nested call for another actor is authorized on its own" do
      Application.put_env(:dobro_cqrs, :authorizer, GrantsRead)
      inner = pipeline_context(%{middleware: [Auth], policy: ["manage"]})

      outer =
        pipeline_context(%{
          middleware: [Auth],
          policy: ["read"],
          run: fn -> Pipeline.execute(inner, exec_ctx(%{id: 8, type: "user"})) end
        })

      assert {:error, %Dobro.Error{reason: :forbidden}} =
               Pipeline.execute(outer, exec_ctx(%{id: 7, type: "user"}))
    end

    test "top_level/1 authorizes the routes it runs, then restores the pass" do
      Application.put_env(:dobro_cqrs, :authorizer, GrantsRead)
      inner = pipeline_context(%{middleware: [Auth], policy: ["manage"]})
      user = %{id: 7, type: "user"}

      outer =
        pipeline_context(%{
          middleware: [Auth],
          policy: ["read"],
          run: fn ->
            tool = Auth.top_level(fn -> Pipeline.execute(inner, exec_ctx(user)) end)
            after_tool = Pipeline.execute(inner, exec_ctx(user))
            {:ok, {tool, after_tool}}
          end
        })

      assert {:ok, {{:error, %Dobro.Error{reason: :forbidden}}, {:ok, :ran}}} =
               Pipeline.execute(outer, exec_ctx(user))
    end

    test "rejects missing actor" do
      pc = pipeline_context(%{middleware: [Auth]})

      assert {:error, %Dobro.Error{reason: :not_authorized}} =
               Pipeline.execute(pc, exec_ctx(nil))
    end
  end

  describe "Logger" do
    test "does not alter the result" do
      pc = pipeline_context(%{middleware: [Logger], run: fn -> {:ok, %{value: 1}} end})
      assert {:ok, %{value: 1}} = Pipeline.execute(pc, exec_ctx(%{id: 1, type: "user"}))
    end

    test "logs the route, actor and outcome, never args or results" do
      pc =
        pipeline_context(%{
          middleware: [Logger],
          args: %{password: "s3cret-arg"},
          run: fn -> {:ok, %{token: "s3cret-result"}} end
        })

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          Pipeline.execute(pc, exec_ctx(%{id: 7, type: "user"}))
        end)

      assert log =~ "actor=user:7"
      assert log =~ "outcome=ok"
      refute log =~ "s3cret"
    end

    test "logs error reasons, not error descriptions" do
      pc =
        pipeline_context(%{
          middleware: [Logger],
          run: fn -> {:error, Dobro.Error.new(:invalid, description: "s3cret detail")} end
        })

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          Pipeline.execute(pc, exec_ctx(nil))
        end)

      assert log =~ "outcome=error(invalid)"
      refute log =~ "s3cret"
    end
  end

  describe "default middleware resolution" do
    test "default_middleware falls back to Logger, Auth, and Tenant" do
      Application.delete_env(:dobro_cqrs, :api_middleware)

      assert Dobro.App.Api.default_middleware() == [Logger, Auth, Tenant]
    end

    test "default_middleware reads Application config" do
      Application.put_env(:dobro_cqrs, :api_middleware, [])
      assert Dobro.App.Api.default_middleware() == []
    end

    test "onion order runs Logger then Auth around run" do
      pc =
        pipeline_context(%{
          policy: :public,
          middleware: [Logger, Auth],
          run: fn -> {:ok, :inner} end
        })

      assert {:ok, :inner} = Pipeline.execute(pc, exec_ctx(nil))
    end
  end

  describe "before_run hooks" do
    test "mutate PipelineContext before the onion" do
      pc =
        pipeline_context(%{
          policy: :public,
          middleware: [],
          before_run: [
            fn ctx -> %{ctx | args: Map.put(ctx.args, :hooked, true)} end
          ],
          run: fn -> {:ok, :ran} end
        })

      assert {:ok, :ran} = Pipeline.execute(pc, exec_ctx(nil))
    end
  end
end
