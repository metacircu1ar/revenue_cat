defmodule RevenueCatNoEctoRuntime.MixProject do
  use Mix.Project

  def project do
    [
      app: :revenue_cat_no_ecto_runtime,
      version: "0.1.0",
      elixir: "~> 1.15",
      deps: deps()
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp deps do
    [
      {:revenue_cat, path: "../.."},
      {:plug, "~> 1.0"}
    ]
  end
end
