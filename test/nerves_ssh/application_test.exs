# SPDX-FileCopyrightText: 2022 Steffen Deusch
# SPDX-FileCopyrightText: 2023 Frank Hunleth
# SPDX-FileCopyrightText: 2023 Jon Carstens
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule NervesSSH.ApplicationTest do
  # These tests modify the global application environment so they can't be run concurrently
  use ExUnit.Case, async: false

  @rsa_public_key String.trim(File.read!("test/fixtures/good_user_dir/id_rsa.pub"))

  defp ssh_run(cmd) do
    ssh_options = [
      ip: ~c"127.0.0.1",
      port: 2222,
      user_interaction: false,
      silently_accept_hosts: true,
      save_accepted_host: false,
      user: ~c"test_user",
      password: ~c"password",
      user_dir: Path.absname("test/fixtures/good_user_dir")
    ]

    with {:ok, conn} <- SSHEx.connect(ssh_options) do
      SSHEx.run(conn, cmd)
    end
  end

  # NervesSSH starts the daemon in handle_continue/2, so make a synchronous
  # call to the GenServer to ensure that the daemon is listening
  defp wait_for_daemon() do
    _ = :sys.get_state(NervesSSH)
    :ok
  end

  test "PBKDF2 configuration alone does not start a daemon" do
    was_running = Enum.any?(Application.started_applications(), &(elem(&1, 0) == :nerves_ssh))
    previous_env = Application.get_all_env(:nerves_ssh)

    if was_running, do: assert(:ok == Application.stop(:nerves_ssh))
    Enum.each(previous_env, fn {key, _} -> Application.delete_env(:nerves_ssh, key) end)

    on_exit(fn ->
      if Enum.any?(Application.started_applications(), &(elem(&1, 0) == :nerves_ssh)) do
        :ok = Application.stop(:nerves_ssh)
      end

      for {key, _} <- Application.get_all_env(:nerves_ssh),
          do: Application.delete_env(:nerves_ssh, key)

      Application.put_all_env(nerves_ssh: previous_env)
      if was_running, do: :ok = Application.start(:nerves_ssh)
    end)

    Application.put_env(:nerves_ssh, :pbkdf2_iterations, 1_000)
    assert :ok == Application.start(:nerves_ssh)
    assert Process.whereis(NervesSSH) == nil
    assert Supervisor.which_children(NervesSSH.Supervisor) == []
    assert NervesSSH.PBKDF2.default_iterations() == 1_000
  end

  @tag :has_good_sshd_exec
  test "stopping and starting the application" do
    # The application is running, but without a config. Stop
    # it, so that we can set a config and have it autostart.
    assert :ok == Application.stop(:nerves_ssh)

    Application.put_all_env([
      {:nerves_ssh,
       port: 2222,
       authorized_keys: [@rsa_public_key],
       user_dir: Path.absname("test/fixtures/system_dir"),
       system_dir: Path.absname("test/fixtures/system_dir")}
    ])

    assert :ok == Application.start(:nerves_ssh)
    wait_for_daemon()
    assert {:ok, ":started_once?", 0} == ssh_run(":started_once?")

    assert :ok == Application.stop(:nerves_ssh)
    Process.sleep(25)
    assert {:error, :econnrefused} == ssh_run(":really_stopped?")

    assert :ok == Application.start(:nerves_ssh)
    wait_for_daemon()
    assert {:ok, ":started_again?", 0} == ssh_run(":started_again?")

    assert :ok == Application.stop(:nerves_ssh)
    Application.put_all_env(nerves_ssh: [])
    Process.sleep(25)
  end
end
