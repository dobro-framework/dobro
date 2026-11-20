defmodule Dobro.App.Authorizer do
  @moduledoc """
  Decides whether a signed-in actor may run a route.

  `Dobro.App.Api.Middleware.Auth` calls the configured authorizer for every
  route that is neither `:public` nor `:authenticated`, once it has an actor:

      config :dobro_cqrs, authorizer: MyApp.Authorizer

  `resource` is the route's Api namespace and `actions` the route's policies;
  the actor passes when it holds **any** of them. The default allows every
  actor, which is the behaviour before authorizers existed.
  """

  alias Dobro.App.ExecutionContext

  @callback authorize(
              actor :: map(),
              resource :: String.t(),
              actions :: [String.t()],
              ExecutionContext.t()
            ) :: :ok | {:error, Dobro.Error.t()}

  @doc "The configured authorizer module."
  @spec impl() :: module()
  def impl, do: Application.get_env(:dobro_cqrs, :authorizer, __MODULE__.AllowAll)

  @doc "The error an authorizer returns when the actor lacks every action."
  @spec forbidden(String.t(), [String.t()]) :: Dobro.Error.t()
  def forbidden(resource, actions) do
    Dobro.Error.new(:forbidden,
      description: "You do not have permission to perform this action",
      context: %{resource: resource, actions: actions}
    )
  end

  defmodule AllowAll do
    @moduledoc "Allows every actor (the default)."
    @behaviour Dobro.App.Authorizer

    @impl true
    def authorize(_actor, _resource, _actions, _context), do: :ok
  end
end
