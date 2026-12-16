defmodule Dobro.App.QueryHandler do
  @moduledoc """
  Behaviour and macros for **application query handlers**.

  Handlers validate scope, convert query payloads to DTOs, and call read repo
  functions. The second argument to `handle/2` is a **repo function atom** —
  typically the `:as` name from an infrastructure `defread`, or a custom
  function on the read repo adapter.

  A handler declares each query it answers with `handle`, either form; one that
  declares none fails to compile.

  See the [dobro_cqrs README](readme.html) for how application queries connect
  to infrastructure queries in `dobro_ecto`.
  """
  alias Dobro.App.ExecutionContext

  @callback execute(term()) :: {:ok, term()} | {:error, term()}
  @callback execute(term(), ExecutionContext.t()) :: {:ok, term()} | {:error, term()}

  # A route calls `execute/2`. `handle Query, :repo_fn` also defines `execute/1`,
  # to run a query without a context; a block handler does not.
  @optional_callbacks execute: 1

  defmodule State do
    @moduledoc """
    The QueryHandler state
    - result: The final result of the query
    - workspace: The workspace of the query, which can be used to store intermediate results
    """
    defstruct result: %{}, workspace: %{}
  end

  defmacro __using__(opts \\ []) do
    repo = Keyword.get(opts, :repo)

    repo_fun =
      if repo do
        quote do
          def repo(opts \\ []), do: unquote(repo).adapter(opts)

          @doc false
          def __repo_port__, do: unquote(repo)
        end
      else
        quote do
          def repo(_opts \\ []), do: nil

          @doc false
          def __repo_port__, do: nil
        end
      end

    quote location: :keep do
      @behaviour Dobro.App.QueryHandler

      import Dobro.App.QueryHandler, only: [handle: 2, handle: 4]

      Module.register_attribute(__MODULE__, :dobro_handles, accumulate: true)
      Module.register_attribute(__MODULE__, :dobro_handled_queries, accumulate: true)
      @before_compile Dobro.App.QueryHandler
      import Dobro.App.QueryHandler.Pipeline, except: [call: 3, call: 4]
      import Dobro.Pipeline, except: [finalize: 1, finalize: 2]
      alias Dobro.Pipeline

      unquote(repo_fun)

      defp call(pipeline, repo_fn, opts \\ []),
        do: Dobro.App.QueryHandler.Pipeline.call(pipeline, repo_fn, repo(), opts)
    end
  end

  defmacro handle(query_module, repo_fn) do
    quote location: :keep do
      @dobro_handles {unquote(query_module), unquote(repo_fn)}
      @dobro_handled_queries unquote(query_module)

      def execute(%unquote(query_module){} = query) do
        pipeline(query)
        |> call(unquote(repo_fn))
        |> finalize(:result)
      end

      def execute(%unquote(query_module){} = query, %ExecutionContext{} = execution_context) do
        pipeline(query, execution_context)
        |> call(unquote(repo_fn))
        |> finalize(:result)
      end
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    if Module.get_attribute(env.module, :dobro_handled_queries) == [] do
      raise CompileError,
        file: env.file,
        line: env.line,
        description:
          "#{inspect(env.module)} handles no query: declare one with `handle Query, :repo_fn` " <>
            "or `handle Query, query, context do … end`"
    end

    quote do
      @doc false
      # `{query_module, repo_fn}` for each `handle Query, :repo_fn`, for tooling
      # such as `Dobro.Testing.QueryCoverage`. Block handlers are not listed.
      def __handles__, do: Enum.reverse(@dobro_handles)
    end
  end

  defmacro handle(query_module, query_var, execution_context, do: block) do
    quote location: :keep do
      @dobro_handled_queries unquote(query_module)

      def execute(
            %unquote(query_module){} = unquote(query_var),
            %ExecutionContext{} = unquote(execution_context)
          ) do
        unquote(block)
      end
    end
  end
end
