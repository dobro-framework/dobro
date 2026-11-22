# Used by "mix format".
[
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  import_deps: [
    :ecto,
    :ecto_sql,
    :dobro_spec,
    :dobro_schema,
    :dobro_domain,
    :dobro_ecto,
    :dobro_cqrs,
    :dobro_runtime
  ]
]
