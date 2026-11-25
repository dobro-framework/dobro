defmodule Dobro.App.QueryHandler.Pipeline do
  @moduledoc """
  Query-handler pipeline: entry points, repo execution, input preparation,
  and result finalization.
  """

  alias Dobro.App.DataTransfer.DTO
  alias Dobro.App.ResultCaster
  alias Dobro.App.ExecutionContext
  alias Dobro.App.QueryHandler.State
  alias Dobro.App.ScopePolicy
  alias Dobro.Infra.Data.ReadRepo
  alias Dobro.Pipeline
  alias Dobro.Tenant

  import Dobro.Pipeline, except: [finalize: 1, finalize: 2]

  @doc "Initialises a query-handler pipeline from the input query struct."
  def pipeline(%_{} = query) do
    state = %State{}
    Pipeline.new(state: state, input: query, config: %{})
  end

  @doc """
  Initialises a query-handler pipeline with execution context.

  The read is narrowed to the query's selection (what its route was asked
  for), or to one set on the context by a direct caller. The context the
  pipeline keeps has none, so a handler passing it on does not narrow the
  routes it calls.
  """
  def pipeline(%_{} = query, %ExecutionContext{} = execution_context) do
    state = %State{}
    selection = Dobro.App.Query.selection(query) || execution_context.selection

    Pipeline.new(
      state: state,
      input: query,
      config: %{execution_context: %{execution_context | selection: nil}, selection: selection}
    )
    |> setup_scope()
  end

  @doc "Resolves the request's context (a tenant, or global) onto the pipeline config."
  def setup_scope(%Pipeline{} = pipeline) do
    execution_context = Map.get(pipeline.config, :execution_context, %ExecutionContext{})

    case Tenant.normalize(execution_context.tenant) do
      {:ok, tenant} ->
        pipeline
        |> put_in([Access.key(:config), Access.key(:tenant)], tenant)
        |> put_in(
          [Access.key(:config), Access.key(:execution_context)],
          %{execution_context | tenant: tenant}
        )

      {:error, reason} ->
        raise Dobro.App.Scope.Error, message: normalize_error_message(reason)
    end
  end

  defp normalize_error_message(%Dobro.Error{reason: _reason, description: description})
       when is_binary(description) and description != "" do
    description
  end

  defp normalize_error_message(%Dobro.Error{reason: reason}), do: to_string(reason)
  defp normalize_error_message(reason) when is_binary(reason), do: reason
  defp normalize_error_message(reason), do: inspect(reason)

  def put_result(pipeline, result) do
    put_in(pipeline.state.result, result)
  end

  def put_in_workspace(pipeline, key, value) do
    put_in(pipeline.state.workspace[key], value)
  end

  def get_from_workspace(pipeline, key) do
    pipeline.state.workspace[key]
  end

  @doc """
  Invokes a read-repo function and stores the result on the pipeline.

  The read is narrowed to the request's selection (the GraphQL fields asked
  for). A handler that computes its result from the row, rather than returning
  it, passes `selection: :all` to read every declared field and preload.
  """
  def call(%Pipeline{} = pipeline, repo_fn, default_repo, opts \\ []) do
    as = Keyword.get(opts, :as)
    repo = Keyword.get(opts, :repo, default_repo)
    all? = Keyword.get(opts, :selection) == :all

    bind(pipeline, fn pipeline ->
      read_pipeline = if all?, do: without_selection(pipeline), else: pipeline
      repo_args = build_repo_args(read_pipeline, repo, repo_fn)

      do_call(pipeline, repo_fn, as, repo, repo_args)
    end)
  end

  defp without_selection(%Pipeline{config: %{selection: _}} = pipeline),
    do: put_in(pipeline.config.selection, nil)

  defp without_selection(pipeline), do: pipeline

  defp build_repo_args(
         %Pipeline{config: %{execution_context: _} = config} = pipeline,
         repo,
         repo_fn
       ) do
    Code.ensure_loaded(repo)
    maybe_validate_scope!(config, repo)
    ensure_repo_fn_exists!(repo, repo_fn, repo_context_mode(repo))

    case repo_context_mode(repo) do
      :tenant ->
        [
          query_dto(pipeline),
          repo_context!(config)
        ]

      :none ->
        args = [query_dto(pipeline)]

        if function_exported?(repo, repo_fn, 2) and selected?(config) do
          args ++ [repo_context(config)]
        else
          args
        end
    end
  end

  defp build_repo_args(%Pipeline{} = pipeline, repo, repo_fn) do
    Code.ensure_loaded(repo)
    maybe_validate_scope!(pipeline.config, repo)
    ensure_repo_fn_exists!(repo, repo_fn, :none)

    case repo_context_mode(repo) do
      :tenant ->
        raise("Repository function #{inspect(repo)}.#{repo_fn}/2 requires an execution context")

      :none ->
        [Map.from_struct(pipeline.input)]
    end
  end

  defp repo_context_mode(repo) do
    if function_exported?(repo, :context_mode, 0), do: repo.context_mode(), else: :none
  end

  defp scope_tenant!(%{tenant: tenant}) when not is_nil(tenant), do: tenant

  defp scope_tenant!(_config) do
    raise "Tenant context is required for tenant-scoped repository access"
  end

  defp ensure_repo_fn_exists!(repo, repo_fn, :tenant) do
    unless function_exported?(repo, repo_fn, 2) do
      raise(
        "Repository function #{inspect(repo)}.#{repo_fn}/2 is required for tenant context mode"
      )
    end
  end

  defp ensure_repo_fn_exists!(repo, repo_fn, :none) do
    unless function_exported?(repo, repo_fn, 1) or function_exported?(repo, repo_fn, 2) do
      raise(
        "Repository function #{inspect(repo)}.#{repo_fn}/1 or /2 is required for global context mode"
      )
    end
  end

  defp query_dto(pipeline) do
    pipeline.input
    |> DTO.to_dto()
  end

  defp repo_context!(config) do
    ReadRepo.Context.new(tenant: scope_tenant!(config), selection: Map.get(config, :selection))
  end

  defp repo_context(config) do
    ReadRepo.Context.new(tenant: scope_tenant(config), selection: Map.get(config, :selection))
  end

  defp scope_tenant(%{tenant: tenant}), do: tenant
  defp scope_tenant(_), do: nil

  defp selected?(%{selection: selection}) when not is_nil(selection), do: true
  defp selected?(_config), do: false

  defp maybe_validate_scope!(%{tenant: tenant}, repo) when not is_nil(tenant) do
    ScopePolicy.validate_context!(tenant, repo)
  end

  defp maybe_validate_scope!(_config, _repo), do: :ok

  defp do_call(%Pipeline{} = pipeline, repo_fn, as, repo, repo_args) do
    case repo |> apply(repo_fn, repo_args) do
      {:ok, result} ->
        if as, do: put_in_workspace(pipeline, as, result), else: put_result(pipeline, result)

      {:error, errors} when is_list(errors) ->
        merge_errors(pipeline, errors)

      {:error, error} ->
        add_error(pipeline, error)

      result ->
        if as, do: put_in_workspace(pipeline, as, result), else: put_result(pipeline, result)
    end
  end

  @doc "Converts a handler result to DTOs when successful."
  def emit({:ok, result}), do: {:ok, DTO.to_dto(result)}
  def emit({:error, result}), do: {:error, result}
  def emit(result), do: result

  @doc """
  Finalizes a query pipeline and casts the payload to the query's `result` type.
  """
  def finalize(%Pipeline{input: %mod{}} = pipeline, :result) do
    case Pipeline.finalize(pipeline, :result) do
      {:ok, result} -> ResultCaster.cast_message_result(mod, result)
      other -> other
    end
  end

  def finalize(%Pipeline{} = pipeline, keys), do: Pipeline.finalize(pipeline, keys)
  def finalize(%Pipeline{} = pipeline), do: Pipeline.finalize(pipeline)
end
