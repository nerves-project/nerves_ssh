# SPDX-FileCopyrightText: 2026 Frank Hunleth
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.NervesSsh.GenPassword do
  @shortdoc "Generate a NervesSSH password hash"

  @moduledoc """
  Prompts for a password and prints a salted NervesSSH password hash

      mix nerves_ssh.gen_password [--iterations COUNT]

  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, positional, invalid} = OptionParser.parse(args, strict: [iterations: :integer])

    if invalid != [] do
      Mix.raise("Invalid options: #{inspect(invalid)}")
    end

    if positional != [] do
      Mix.raise("Unexpected arguments: #{Enum.join(positional, " ")}")
    end

    iterations =
      case Keyword.fetch(opts, :iterations) do
        {:ok, iterations} -> iterations
        :error -> NervesSSH.PBKDF2.default_iterations()
      end

    if iterations not in 1_000..2_000_000 do
      Mix.raise("Iterations must be between 1000 and 2000000")
    end

    password = Mix.shell().prompt("Password:") |> normalize()

    if password == "", do: Mix.raise("No password was provided")

    Mix.shell().info(NervesSSH.PBKDF2.hash(password, iterations))
  end

  defp normalize(:eof), do: ""
  defp normalize(input), do: String.trim_trailing(input)
end
