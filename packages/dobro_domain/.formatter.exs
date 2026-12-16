# Used by "mix format". The DSL calls below are exported, so an app that
# lists this package in `import_deps` formats them without parentheses.
locals_without_parens = [
  # Aggregates and entities
  identity: 1,
  identity: 2,
  identity: 3,
  state: 1,
  state: 2,
  defapply: 1,
  defapply: 2,
  schema: 1,
  schema: 2,

  # Invariants
  invariant: 1,
  definvariant: 2,

  # Specifications
  defspecification: 2,
  defspecification: 3,

  # Events
  defevent: 2,
  payload: 1,
  payload: 2,
  publish: 1,
  publish: 2
]

[
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  import_deps: [:dobro_schema],
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
