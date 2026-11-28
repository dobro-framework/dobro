defmodule Dobro.App.EventHandler do
  @moduledoc """
  Macro for defining a domain event handler.

  Options:

  - `:stream_name` (required) — the aggregate stream to read.
  - `:start` — where the handler begins the first time it runs: `:end` (the
    default) skips the events already in the outbox; `:retained` replays them.
    The outbox keeps events only for its `retention`; it is not a history.
  - `:concurrency` — how many events may be handled at once. The core Postgres
    transport supports only `1`; leave it unset unless the handler is
    independent per aggregate.
  """
  defmacro __using__(opts \\ []) do
    stream_name = Keyword.fetch!(opts, :stream_name)
    start = Dobro.App.EventHandler.start!(Keyword.get(opts, :start, :end), __CALLER__)
    concurrency = Keyword.get(opts, :concurrency)

    quote do
      use Dobro.Spec.Adapter, port: Dobro.Ports.EventHandler
      @before_compile Dobro.App.EventHandler
      @stream_name unquote(stream_name)
      def __start__, do: unquote(start)
      def __concurrency__, do: unquote(concurrency)
    end
  end

  @doc false
  def start!(start, _env) when start in [:end, :retained], do: start

  def start!(start, env) do
    raise CompileError,
      file: env.file,
      line: env.line,
      description: "start: must be :end or :retained, got: #{Macro.to_string(start)}"
  end

  defmacro __before_compile__(env) do
    ack =
      if Module.defines?(env.module, {:__ack__, 0}) do
        quote do: nil
      else
        quote do
          def __ack__, do: :with_work
        end
      end

    quote do
      def handle(_), do: :ok
      def __stream_name__, do: @stream_name
      unquote(ack)
    end
  end
end
