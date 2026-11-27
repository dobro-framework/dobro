defmodule DobroSchema.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/dobro-framework/dobro"

  def project do
    [
      app: :dobro_schema,
      version: @version,
      elixir: "~> 1.14",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      package: package(),
      docs: docs(),
      description: "Schema, pipeline, and contract validation for Dobro",
      name: "Dobro Schema"
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:jason, "~> 1.2"},
      {:decimal, "~> 2.0 or ~> 3.0"},
      {:ex_phone_number, "~> 0.4.8", optional: true},
      # Optional: richer datetime string formats. Not required for ISO8601.
      # Keeping it optional avoids Timex/gettext/idna conflicts with Phoenix 1.8+.
      {:timex, "~> 3.7 or ~> 4.0", optional: true},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib mix.exs README.md LICENSE*)
    ]
  end

  defp docs do
    [
      main: "readme",
      extras: ["README.md"],
      source_ref: "v#{@version}",
      source_url: "#{@source_url}/tree/main/packages/dobro_schema"
    ]
  end
end
