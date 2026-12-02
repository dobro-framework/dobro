defmodule Dobro.Schema.Type do
  @moduledoc """
  Behaviour for Dobro schema field types (primitives and custom).

  Built-in implementations live under `Dobro.Schema.Types` and are registered
  by atom (`:string`, `:any`, …). A custom type is any module that implements
  this behaviour; use the module itself as the field type.

      field :payload, MyApp.OpaquePayload

  ## Callbacks

  - `new/1` — coerce a raw input value into the typed representation
  - `validate/2` — run a single validator (`:presence`, `{:format, regex}`, …)
  - `cast/1` (optional) — a strict type: `{:ok, value}` (nil and "" are
    `{:ok, nil}`), or `:error` for a value it refuses. A field of such a type
    reports `:invalid` instead of silently becoming nil, as `new/1` would.
  """

  @type validator :: atom() | {atom(), term()}

  @callback new(term()) :: term()
  @callback validate(term(), validator()) :: :ok | {:error, atom()}
  @callback cast(term()) :: {:ok, term()} | :error

  @optional_callbacks cast: 1
end
