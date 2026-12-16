defmodule Dobro.Domain.SpecificationDefinition do
  @moduledoc """
  Macro for defining specifications inside a module that holds them.

  ## Example

      defmodule MyApp.Specifications do
        use Dobro.Domain.SpecificationDefinition

        defspecification TemplateIdentifierMustBeUnique,
          ports: [MyApp.Ports.TemplateReadRepo],
          reason: :template_identifier_must_be_unique,
          description: "Template identifier must be unique" do
          def satisfied_by?(%{contract: contract}) do
            !template_read_repo().template_identifier_exists?(contract)
          end
        end
      end

  `defspecification Name, opts do … end` defines `Name` with
  `use Dobro.Domain.Specification, opts` and the block as its body; see
  `Dobro.Domain.Specification` for the options.
  """

  @doc false
  defmacro __using__(_opts \\ []) do
    quote do
      import Dobro.Domain.SpecificationDefinition,
        only: [defspecification: 2, defspecification: 3]
    end
  end

  @doc """
  Defines a specification module with no options.
  """
  defmacro defspecification(module_name, do: block) do
    define(module_name, [], block)
  end

  @doc """
  Defines a specification module: `opts` are `Dobro.Domain.Specification`'s.
  """
  defmacro defspecification(module_name, opts, do: block) when is_list(opts) do
    define(module_name, opts, block)
  end

  defp define(module_name, opts, block) do
    quote location: :keep do
      defmodule unquote(module_name) do
        use Dobro.Domain.Specification, unquote(opts)

        unquote(block)
      end
    end
  end
end
