# Used by "mix format". The DSL calls below are exported, so an app that
# lists this package in `import_deps` formats them without parentheses.
locals_without_parens = [
  # Adapter registry
  register: 1,
  register_child: 1
]

[
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
