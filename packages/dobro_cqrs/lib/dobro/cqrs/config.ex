defmodule Dobro.Cqrs.Config do
  @moduledoc """
  Configuration for the CQRS application layer.

  ## Strategy keys

  | Key | Default | Description |
  |-----|---------|-------------|
  | `:execution_strategy` | `:actor_when_identified` | How aggregate functions run |
  | `:persistence_strategy` | `:stateful` | Where state comes from: `:stateful` (the row) or `:event_sourced` (replayed events) |
  | `:event_store` | `false` | Whether a command's events are journaled in the event store; `:event_sourced` implies it |
  | `:event_delivery_strategy` | `:none` | Whether a command stages its domain events: `:outbox` or `:none` |

  `:outbox` (with `dobro_runtime`) stages events in the configured domain
  outbox, which decides where they go: see `config :dobro_runtime,
  :domain_events` and `Dobro.Runtime.Events`.
  """

  alias Dobro.App.Command.Strategy

  @doc """
  Returns the configured execution strategy shorthand or module tuple.
  """
  @spec execution_strategy() :: term()
  def execution_strategy, do: Strategy.lookup(:execution_strategy, [])

  @doc """
  Returns the configured persistence strategy shorthand or module tuple.
  """
  @spec persistence_strategy() :: term()
  def persistence_strategy, do: Strategy.lookup(:persistence_strategy, [])

  @doc """
  Returns whether events are journaled in the event store by default.
  """
  @spec event_store() :: boolean()
  def event_store, do: Strategy.lookup(:event_store, [])

  @doc """
  Returns the configured event delivery strategy shorthand or module tuple.
  """
  @spec event_delivery_strategy() :: term()
  def event_delivery_strategy, do: Strategy.lookup(:event_delivery_strategy, [])
end
