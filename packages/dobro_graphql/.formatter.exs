# Used by "mix format". The DSL calls below are exported, so an app that
# lists this package in `import_deps` formats them without parentheses.
locals_without_parens = [
  # Schema notation
  api: 1,
  api_query: 2,
  api_mutation: 2,
  api_subscription: 2,
  register_type: 1,
  register_type: 2
]

[
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  import_deps: [
    :ecto,
    :ecto_sql,
    :absinthe,
    :dobro_schema,
    :dobro_domain,
    :dobro_cqrs,
    :dobro_ecto
  ],
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
