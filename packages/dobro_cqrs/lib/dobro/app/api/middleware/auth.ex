defmodule Dobro.App.Api.Middleware.Auth do
  @moduledoc """
  API Auth middleware.

    * `:public` routes need no actor.
    * A `SystemActor` passes every route.
    * Other routes need an actor with an integer `id`. An `:authenticated`
      route needs nothing more; any other route also asks the configured
      `Dobro.App.Authorizer` whether the actor holds one of its actions.

  The authorizer judges the route the actor invoked, not the routes that
  route calls in turn: while a permission-checked route runs, routes it calls
  in the same process for the same actor (one Api reading another through its
  port) only need the actor. Otherwise every role would have to list each Api
  its features read.

  That pass is narrow on purpose:

    * only a route that passed the authorizer grants it; an `:authenticated`
      route does not;
    * it holds for the actor that was authorized, not another one;
    * code that calls routes on someone's behalf without the caller choosing
      them (an AI agent's tools) runs them with `top_level/1`, so each is
      checked against the actor's own grants.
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

    next.()
  end

  def call(
        %PipelineContext{policy: actions} = pipeline_context,
        %ExecutionContext{auth_context: %AuthContext{actor: %{id: id} = actor}} = context,
        next
      )
      when is_integer(id) and is_list(actions) do
    if Process.get(@inside_authorized_route) == actor_key(actor) do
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
        inside_authorized_route(actor, next)

      {:error, error} ->
        Logger.warning("""
        Auth Middleware: Forbidden.
        #{pipeline_context.type}: #{inspect(pipeline_context.name)}
        #{type} ID #{id} lacks #{resource} #{inspect(actions)}
        """)

        {:error, error}
    end
  end

  @doc """
  Runs `fun` as a fresh top-level call: routes it calls are authorized on
  their own, even inside an authorized route. Use it where the routes are not
  the caller's choice, such as an AI agent's tools.
  """
  @spec top_level((-> result)) :: result when result: var
  def top_level(fun) when is_function(fun, 0) do
    previous = Process.delete(@inside_authorized_route)

    try do
      fun.()
    after
      if previous, do: Process.put(@inside_authorized_route, previous)
    end
  end

  defp inside_authorized_route(actor, next) do
    previous = Process.get(@inside_authorized_route)
    Process.put(@inside_authorized_route, actor_key(actor))

    try do
      next.()
    after
      if previous,
        do: Process.put(@inside_authorized_route, previous),
        else: Process.delete(@inside_authorized_route)
    end
  end

  defp actor_key(%{type: type, id: id}), do: {type, id}
  defp actor_key(%{id: id}), do: {nil, id}
end
