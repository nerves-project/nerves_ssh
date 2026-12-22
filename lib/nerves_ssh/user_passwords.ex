# SPDX-FileCopyrightText: 2022 Jon Carstens
# SPDX-FileCopyrightText: 2022 Steffen Deusch
# SPDX-FileCopyrightText: 2023 Frank Hunleth
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule NervesSSH.UserPasswords do
  @moduledoc """
  Default module used for checking User/Password combinations

  This will allow 3 attempts to login with a username and password
  and then send SSH_MSG_DISCONNECT
  """

  alias NervesSSH.PBKDF2

  require Logger

  @spec check(
          name :: GenServer.name(),
          :erlang.string(),
          :erlang.string(),
          :ssh.ip_port(),
          :undefined | non_neg_integer()
        ) ::
          boolean() | :disconnect | {false, non_neg_integer()}
  def check(name, user, password, ip, :undefined), do: check(name, user, password, ip, 0)

  def check(name, user, pwd, ip_port, attempt) do
    attempt = attempt + 1

    authorized?(name, user, pwd) || maybe_disconnect(attempt, user, ip_port)
  end

  @doc false
  @spec authorized?(GenServer.name(), String.t() | charlist(), String.t() | charlist()) ::
          boolean()
  def authorized?(name, user, pwd) do
    user = to_string(user)
    pwd = to_string(pwd)

    config = NervesSSH.configuration(name)

    password = get_password(config, user)

    # Even if password is nil to prevent logins, the verify?/2 call will use time
    # just like a failed password attempt on a normal login.
    PBKDF2.verify?(password, pwd)
  catch
    :exit, _ ->
      false
  end

  defp get_password(config, user) do
    case List.keyfind(config.user_passwords, user, 0) do
      {_u, password} -> password
      nil -> config.unlisted_user_password
    end
  end

  defp maybe_disconnect(attempt, user, {ip, port}) when attempt >= 3 do
    Logger.info("[NervesSSH] Rejected #{user}@#{:inet.ntoa(ip)}:#{port} after 3 failed attempts")
    :disconnect
  end

  defp maybe_disconnect(attempt, _, _), do: {false, attempt}
end
