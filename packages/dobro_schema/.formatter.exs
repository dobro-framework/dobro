# Used by "mix format". The DSL calls below are exported, so an app that
# lists this package in `import_deps` formats them without parentheses.
locals_without_parens = [
  # Schemas and contracts
  schema: 1,
  schema: 2,
  defschema: :*,
  defcontract: :*,
  field: 2,
  field: 3,
  extend: 1,
  extend: 2,
  configure: 2,
  list_of: 1,
  non_null: 1,
  one_of: 2,
  one_of_input: 1,
  defoneof: 2,
  defoneof: 3,
  defoneof_by: 2,
  defoneof_by: 3,
  shared: 1,

  # Enums
  defenum: 2,
  value: 1,
  value: 2,
  description: 1
]

[
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
