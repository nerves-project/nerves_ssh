# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.NervesSsh.AddUserTest do
  use ExUnit.Case, async: false

  import Igniter.Test

  # What `mix nerves.new` generates minus the nerves_ssh section
  @target_exs """
  import Config

  # Advance the system clock on devices without a real-time clock.
  config :nerves, :erlinit, update_clock: true

  # Import target specific config. This must remain at the bottom
  # of this file so it overrides the configuration defined above.
  # Uncomment to use target specific configurations

  # import_config "\#{Mix.target()}.exs"
  """

  defp add_user(igniter, argv \\ ["--ssh-username", "admin", "--ssh-password", "secret"]) do
    Igniter.compose_task(igniter, "nerves_ssh.add_user", argv)
  end

  defp user_passwords(igniter, path \\ "config/target.exs") do
    source = Rewrite.source!(igniter.rewrite, path)
    path = Path.join(System.tmp_dir!(), "add_user_#{System.unique_integer([:positive])}.exs")
    File.write!(path, Rewrite.Source.get(source, :content))
    on_exit(fn -> File.rm(path) end)

    Config.Reader.read!(path)[:nerves_ssh][:user_passwords]
  end

  test "adds the user with a hash of the password" do
    igniter = test_project(files: %{"config/target.exs" => @target_exs}) |> add_user()

    assert [{"admin", hash}] = user_passwords(igniter)
    assert NervesSSH.PBKDF2.verify?(hash, "secret")
    refute NervesSSH.PBKDF2.verify?(hash, "Secret")
    assert_has_notice(igniter, &(&1 =~ "config/target.exs now lets \"admin\" log in"))
  end

  test "prompts for the password" do
    shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(shell) end)
    send(self(), {:mix_shell_input, :prompt, "from prompt\n"})

    igniter =
      test_project(files: %{"config/target.exs" => @target_exs})
      |> add_user(["--ssh-username", "admin"])

    assert [{"admin", hash}] = user_passwords(igniter)
    assert NervesSSH.PBKDF2.verify?(hash, "from prompt")
  end

  test "merges with the project's nerves_ssh configuration" do
    target_exs = """
    import Config

    config :nerves_ssh,
      port: 2222,
      user_passwords: [{"admin", "old"}, {"other", "hash"}]
    """

    igniter =
      test_project(files: %{"config/target.exs" => target_exs})
      |> add_user(["--ssh-username", "admin", "--ssh-password", "new"])

    assert [{"other", "hash"}, {"admin", hash}] = user_passwords(igniter)
    assert NervesSSH.PBKDF2.verify?(hash, "new")
    assert igniter |> diff(only: "config/target.exs") =~ "port: 2222"
  end

  test "uses config/config.exs without a config/target.exs" do
    igniter = test_project() |> add_user()

    assert [{"admin", _hash}] = user_passwords(igniter, "config/config.exs")
  end

  test "is idempotent" do
    test_project(files: %{"config/target.exs" => @target_exs})
    |> add_user()
    |> apply_igniter!()
    |> add_user()
    |> assert_unchanged()
  end

  test "rejects missing or bad usernames and empty passwords" do
    project = test_project(files: %{"config/target.exs" => @target_exs})

    assert_has_issue(add_user(project, ["--ssh-password", "x"]), &(&1 =~ "--ssh-username"))

    assert_has_issue(
      add_user(project, ["--ssh-username", "a b", "--ssh-password", "x"]),
      &(&1 =~ "Invalid --ssh-username")
    )

    assert_has_issue(
      add_user(project, ["--ssh-username", "admin", "--ssh-password", ""]),
      &(&1 =~ "between 1 and 1024")
    )
  end

  test "user_passwords that isn't a list is an issue" do
    target_exs = """
    import Config

    config :nerves_ssh, user_passwords: users()
    """

    igniter = test_project(files: %{"config/target.exs" => target_exs}) |> add_user()

    assert_unchanged(igniter, "config/target.exs")
    assert_has_issue(igniter, &(&1 =~ "isn't a list"))
    assert igniter.notices == []
  end
end
