defmodule Dobro.App.Api.Middleware.Auth do
  @moduledoc """
  API Auth middleware.

    * `:public` routes need no actor.
    * A `SystemActor` passes every route.
    * Other routes need an actor with an integer `id`. An `:authenticated`
      route needs nothing more; any other route also asks the configured
      `Dobro.App.Authorizer` whether the actor holds one of its actions.

  The authorizer judges the route the actor invoked, not the routes that
  route calls in turn: while an authorized route runs, routes it calls in the
  same process (one Api reading another through its port) only need the
  actor. Otherwise every role would have to list each Api its features read.
  """

  use Dobro.App.Api.Middleware

  require Logger
  alias Dobro.App.Api.Pipeline.PipelineContext
  alias Dobro.App.Auth.{AuthContext, SystemActor}
  alias Dobro.App.{Authorizer, ExecutionContext}

  @inside_authorized_route {__MODULE__, :inside_authorized_route}

  def call(
        %PipelineContext{policy: :public} = _pipeline_context,
        _context,
        next
      ) do
    Logger.debug("Auth Middleware: Public policy, skipping authorization check.\n")

    next.()
  end

  def call(
        %PipelineContext{} = _pipeline_context,
        %ExecutionContext{
          auth_context: %AuthContext{actor: %SystemActor{type: type}} = _context
        },
        next
      )
      when is_atom(type) do
    Logger.debug("Auth Middleware: Authorized as System Actor #{type}.\n")

    next.()
  end

  def call(
        %PipelineContext{policy: :authenticated},
        %ExecutionContext{auth_context: %AuthContext{actor: %{id: id, type: type}}},
        next
      )
      when is_integer(id) do
    Logger.debug("Auth Middleware: Authenticated as #{type} ID #{id}.\n")

    inside_authorized_route(next)
  end

  def call(
        %PipelineContext{policy: actions} = pipeline_context,
        %ExecutionContext{auth_context: %AuthContext{actor: %{id: id} = actor}} = context,
        next
      )
      when is_integer(id) and is_list(actions) do
    if Process.get(@inside_authorized_route) do
      next.()
    else
      authorize(pipeline_context, actor, context, next)
    end
  end

  def call(pipeline_context, context, _next) do
    Logger.warning(
      "Auth Middleware: Not authorized. #{pipeline_context.type} " <>
        "#{Dobro.App.Api.Middleware.Logger.route(pipeline_context.name)} " <>
        "actor=#{Dobro.App.Api.Middleware.Logger.actor(Map.get(context, :auth_context))} " <>
        "tenant=#{Dobro.App.Api.Middleware.Logger.tenant(Map.get(context, :tenant))}"
    )

    {:error,
     Dobro.Error.new(:not_authorized,
       description: "You are not authorized to perform this action"
     )}
  end

  defp authorize(
         %PipelineContext{policy: actions, resource: resource} = pipeline_context,
         %{id: id, type: type} = actor,
         context,
         next
       ) do
    case Authorizer.impl().authorize(actor, resource, actions, context) do
      :ok ->
        Logger.debug("Auth Middleware: Authorized as #{type} ID #{id}.\n")
        inside_authorized_route(next)

      {:error, error} ->
        Logger.warning("""
        Auth Middleware: Forbidden.
        #{pipeline_context.type}: #{inspect(pipeline_context.name)}
        #{type} ID #{id} lacks #{resource} #{inspect(actions)}
        """)

        {:error, error}
    end
  end

  defp inside_authorized_route(next) do
    outer? = !Process.get(@inside_authorized_route)
    Process.put(@inside_authorized_route, true)

    try do
      next.()
    after
      if outer?, do: Process.delete(@inside_authorized_route)
    end
  end
end
