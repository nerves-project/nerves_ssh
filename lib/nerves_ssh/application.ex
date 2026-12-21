# SPDX-FileCopyrightText: 2020 Frank Hunleth
# SPDX-FileCopyrightText: 2020 Jon Carstens
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule NervesSSH.Application do
  @moduledoc false

  use Application

  alias NervesSSH.Options

  if Application.get_all_env(:nerves_ssh) == [] and
       Application.get_all_env(:nerves_firmware_ssh) != [] do
    raise """
    :nerves_ssh isn't configured, but :nerves_firmware_ssh is.

    This is probably not right. If you recently upgraded to :nerves_ssh or
    a library that uses it like :nerves_pack, you'll need to edit your config.exs
    and rename references to :nerves_firmware_ssh to :nerves_ssh. See
    https://nerves-ssh.hexdocs.pm/readme.html#configuration.

    To use both :nerves_ssh and :nerves_firmware_ssh simultaneously, supply a
    :nerves_ssh config to bypass this error.
    """
  end

  @impl Application
  def start(_type, _args) do
    app_env = Application.get_all_env(:nerves_ssh)

    children =
      if start_nerves_ssh?(app_env),
        do: [{NervesSSH, Options.with_defaults(app_env)}],
        else: []

    opts = [strategy: :one_for_one, name: NervesSSH.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp start_nerves_ssh?(env) do
    # Check if the user specified any daemon-specific options. If not,
    # don't start the daemon automatically since the user intends to start
    # it via a supervision tree of their own.

    # Notes:
    # PBKDF2 options are ignored since they're accessed outside of the daemon too.

    Keyword.drop(env, [:pbkdf2_iterations]) != []
  end
end
