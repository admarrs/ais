defmodule ExAIS.MixProject do
  use Mix.Project

  @source_url "https://github.com/admarrs/ais"
  @version "0.3.0"

  def project do
    [
      app: :exais,
      version: @version,
      elixir: "~> 1.17",
      name: "ExAis",
      source_url: @source_url,
      elixirc_paths: elixirc_paths(Mix.env()),
      aliases: aliases(),
      package: package(),
      deps: deps(),
      docs: docs(),
      start_permanent: Mix.env() == :prod,
      test_coverage: [tool: ExCoveralls],
      preferred_cli_env: [
        coveralls: :test,
        "coveralls.detail": :test,
        "coveralls.post": :test,
        "coveralls.html": :test,
        "coveralls.cobertura": :test
      ]
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger]
    ]
  end

  def cli do
    [
      coveralls: :test,
      "coveralls.detail": :test,
      "coveralls.post": :test,
      "coveralls.html": :test,
      "coveralls.cobertura": :test
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # dev & test deps
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false, warn_if_outdated: true},

      # test deps
      {:excoveralls, "~> 0.18", only: :test}
    ]
  end

  defp aliases do
    [
      precommit: ["compile --warning-as-errors", "deps.unlock --unused", "format", "test"],
      bump: &bump_version/1
    ]
  end

  # `mix bump 0.3.0` rewrites the version in mix.exs and README.md, commits,
  # and creates an annotated tag. Pushing the tag triggers the CI publish job.
  defp bump_version([new_version]) do
    current = Version.parse!(@version)

    case Version.parse(new_version) do
      {:ok, new} ->
        if Version.compare(new, current) != :gt,
          do: Mix.raise("#{new_version} is not greater than current version #{@version}")

      :error ->
        Mix.raise("Invalid version: #{inspect(new_version)}")
    end

    if git!(["status", "--porcelain"]) != "",
      do: Mix.raise("Working tree is not clean; commit or stash first")

    replace_once!("mix.exs", ~s(@version "#{@version}"), ~s(@version "#{new_version}"))

    replace_once!(
      "README.md",
      ~s({:exais, "~> #{@version}"}),
      ~s({:exais, "~> #{new_version}"})
    )

    git!(["commit", "-am", "Release v#{new_version}"])
    git!(["tag", "-a", "v#{new_version}", "-m", "v#{new_version}"])

    Mix.shell().info("""
    Tagged v#{new_version}. To publish to Hex via CI:

        git push origin main --follow-tags
    """)
  end

  defp bump_version(_args), do: Mix.raise("Usage: mix bump X.Y.Z")

  defp replace_once!(path, from, to) do
    contents = File.read!(path)

    case length(String.split(contents, from)) - 1 do
      1 -> File.write!(path, String.replace(contents, from, to))
      n -> Mix.raise("Expected exactly one #{inspect(from)} in #{path}, found #{n}")
    end
  end

  defp git!(args) do
    case System.cmd("git", args, stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      {out, code} -> Mix.raise("git #{Enum.join(args, " ")} failed (#{code}): #{out}")
    end
  end

  defp package do
    [
      description: description(),
      files: ["lib", "mix.exs", "README*", "LICENSE", "CHANGELOG.md"],
      exclude_patterns: ["_build", "deps", "test", "*~"],
      maintainers: ["Alan Marrs"],
      licenses: ["MIT"],
      links: %{
        Changelog: "#{@source_url}/blob/main/CHANGELOG.md",
        GitHub: @source_url
      },
      exclude_patterns: [~r/.*~/]
    ]
  end

  defp description do
    """
    Elixir library for decoding AIS data.
    """
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      source_url: @source_url,
      extras: ["README.md", "CHANGELOG.md"]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]
end
