# SPDX-FileCopyrightText: 2026 Frank Hunleth
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.NervesSsh.GenPassword do
  @shortdoc "Generate a NervesSSH password hash"

  @moduledoc """
  Prompts for a password and prints a salted NervesSSH password hash

      mix nerves_ssh.gen_password

  """

  use Mix.Task

  @impl Mix.Task
  def run(_) do
    password = Mix.shell().prompt("Password:") |> normalize()

    if password == "", do: Mix.raise("No password was provided")

    Mix.shell().info(NervesSSH.PBKDF2.hash(password))
  end

  defp normalize(:eof), do: ""
  defp normalize(input), do: String.trim_trailing(input)
end
