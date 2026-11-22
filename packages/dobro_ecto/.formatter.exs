# Used by "mix format". The DSL calls below are exported, so an app that
# lists this package in `import_deps` formats them without parentheses.
locals_without_parens = [
  # Read-repo queries (defquery and the calls its block takes)
  defquery: 2,
  defquery: 3,
  fields: 1,
  field: 2,
  field: 3,
  join: 2,
  join: 3,
  filterable: 1,
  sortable: 1,
  facets: 1,
  default_order: 1,
  count: 1,
  exclude: 1,
  query: 1,
  preload: :*,
  enrich: :*
]

[
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  import_deps: [:ecto, :ecto_sql, :dobro_spec, :dobro_schema, :dobro_domain],
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
