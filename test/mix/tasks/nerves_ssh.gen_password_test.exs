# SPDX-FileCopyrightText: 2026 Frank Hunleth
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.NervesSsh.GenPasswordTest do
  use ExUnit.Case

  alias Mix.Tasks.NervesSsh.GenPassword

  setup do
    previous_shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(previous_shell) end)
    :ok
  end

  test "prints a hash of the entered password" do
    send(self(), {:mix_shell_input, :prompt, "password\n"})
    assert :ok = GenPassword.run([])
    assert_received {:mix_shell, :prompt, ["Password:"]}
    assert_received {:mix_shell, :info, [hash]}
    assert NervesSSH.PBKDF2.verify?(hash, "password")
  end

  test "uses the configured default iterations" do
    previous = Application.fetch_env(:nerves_ssh, :pbkdf2_iterations)
    Application.put_env(:nerves_ssh, :pbkdf2_iterations, 1_000)

    on_exit(fn ->
      case previous do
        :error -> Application.delete_env(:nerves_ssh, :pbkdf2_iterations)
        {:ok, value} -> Application.put_env(:nerves_ssh, :pbkdf2_iterations, value)
      end
    end)

    send(self(), {:mix_shell_input, :prompt, "password\n"})
    assert :ok = GenPassword.run([])
    assert_received {:mix_shell, :info, [hash]}
    assert String.starts_with?(hash, "pbkdf2_sha256$1000$")
    runtime_hash = NervesSSH.PBKDF2.normalize("password")
    assert String.starts_with?(runtime_hash, "pbkdf2_sha256$1000$")
    assert NervesSSH.PBKDF2.verify?(runtime_hash, "password")
  end

  test "accepts an iteration count argument" do
    send(self(), {:mix_shell_input, :prompt, "password\n"})
    assert :ok = GenPassword.run(["--iterations", "1200"])
    assert_received {:mix_shell, :info, [hash]}
    assert String.starts_with?(hash, "pbkdf2_sha256$1200$")
    assert NervesSSH.PBKDF2.verify?(hash, "password")
  end

  test "rejects empty and EOF" do
    for password <- ["\n", "\r\n", :eof] do
      send(self(), {:mix_shell_input, :prompt, password})
      assert_raise Mix.Error, fn -> GenPassword.run([]) end
    end
  end

  test "rejects unsupported iteration counts" do
    assert_raise Mix.Error, fn -> GenPassword.run(["--iterations", "999"]) end
  end
end
