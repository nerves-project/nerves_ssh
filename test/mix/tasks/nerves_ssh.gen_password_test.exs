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

  test "rejects empty and EOF" do
    for password <- ["\n", "\r\n", :eof] do
      send(self(), {:mix_shell_input, :prompt, password})
      assert_raise Mix.Error, fn -> GenPassword.run([]) end
    end
  end
end
