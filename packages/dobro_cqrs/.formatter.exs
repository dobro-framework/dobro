# Used by "mix format". The DSL calls below are exported, so an app that
# lists this package in `import_deps` formats them without parentheses.
locals_without_parens = [
  # Commands and queries
  defcommand: 2,
  defcommand_handler: 2,
  defcommand_handler: 3,
  defquery: 1,
  defquery: 2,
  defquery_handler: 2,
  defquery_handler: 3,
  identity: 1,
  identity: 2,
  identity: 3,
  create_identity: 1,
  create_identity: 2,
  create_identity: 3,
  load: 1,
  payload: 1,
  result: 1,
  description: 1,
  handle: 2,
  handle: 3,
  handle: 4,

  # APIs
  context: 1,
  route: 1,
  route: 2,
  subscription: 2
]

[
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  import_deps: [:ecto, :ecto_sql, :dobro_spec, :dobro_schema, :dobro_domain, :dobro_ecto],
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
