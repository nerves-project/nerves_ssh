# SPDX-FileCopyrightText: 2020 Frank Hunleth
# SPDX-FileCopyrightText: 2020 Jon Carstens
# SPDX-FileCopyrightText: 2021 Connor Rigby
# SPDX-FileCopyrightText: 2022 Steffen Deusch
# SPDX-FileCopyrightText: 2025 Ben Youngblood
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule NervesSSHTest do
  use ExUnit.Case, async: true

  @password_hash "pbkdf2_sha256$600000$00112233445566778899aabbccddeeff$gcP7MT74Z6xJ77jXqUSRPmhFhtWn6po5cEnG/ri+VGU="
  @username_login [
    user: ~c"test_user",
    password: ~c"password",
    user_dir: Path.absname("test/fixtures/good_user_dir")
  ]
  @key_login [user: ~c"anything_but_root", user_dir: Path.absname("test/fixtures/good_user_dir")]
  @base_ssh_port 4022
  @rsa_public_key String.trim(File.read!("test/fixtures/good_user_dir/id_rsa.pub"))
  @ed25519_public_key String.trim(File.read!("test/fixtures/good_user_dir/id_ed25519.pub"))
  @ed25519_public_key_decoded elem(hd(:ssh_file.decode(@ed25519_public_key, :auth_keys)), 0)

  defp nerves_ssh_config() do
    NervesSSH.Options.with_defaults(
      authorized_keys: [@rsa_public_key],
      user_passwords: [
        {"test_user", @password_hash}
      ],
      system_dir: Path.absname("test/fixtures/system_dir"),
      user_dir: Path.absname("test/fixtures/system_dir"),
      port: ssh_port()
    )
  end

  defp ssh_connect(options \\ @username_login) do
    ssh_options =
      [
        ip: ~c"127.0.0.1",
        port: ssh_port(),
        user_interaction: false,
        silently_accept_hosts: true,
        save_accepted_host: false
      ]
      |> Keyword.merge(options)

    SSHEx.connect(ssh_options)
  end

  defp ssh_run(cmd, options \\ @username_login) do
    with {:ok, conn} <- ssh_connect(options) do
      SSHEx.run(conn, cmd)
    end
  end

  # NervesSSH starts the daemon in handle_continue/2, so make a synchronous
  # call to the GenServer to ensure that the daemon is listening
  defp start_nerves_ssh!(child_spec) do
    pid = start_supervised!(child_spec)
    _ = :sys.get_state(pid)
    pid
  end

  defp ssh_port() do
    Process.get(:ssh_port)
  end

  setup context do
    # Use unique ssh port numbers for each test to support async: true
    Process.put(:ssh_port, @base_ssh_port + context.line)
    :ok
  end

  @tag :has_good_sshd_exec
  test "private key login" do
    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})
    assert {:ok, "2", 0} == ssh_run("1 + 1", @key_login)
  end

  test "limits concurrent SFTP channels on one connection" do
    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})
    assert {:ok, conn} = ssh_connect(@key_login)

    try do
      channels =
        for _ <- 1..8 do
          assert {:ok, channel} = :ssh_sftp.start_channel(conn, timeout: 2_000)
          channel
        end

      case :ssh_sftp.start_channel(conn, timeout: 2_000) do
        {:open_error, _, _, _} -> :ok
        {:error, reason} -> refute reason == :timeout
        other -> flunk("expected the ninth SFTP channel to be refused, got: #{inspect(other)}")
      end

      assert {:ok, _files} = :ssh_sftp.list_dir(hd(channels), ~c".", 2_000)
    after
      :ssh.close(conn)
    end
  end

  @tag :tmp_dir
  test "SFTP reuses handle capacity after a file closes", %{tmp_dir: dir} do
    path = Path.join(dir, "file")
    File.write!(path, "")

    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})
    assert {:ok, conn} = ssh_connect(@key_login)
    on_exit(fn -> :ssh.close(conn) end)
    assert {:ok, channel} = :ssh_sftp.start_channel(conn, timeout: 2_000)

    handles =
      for _ <- 1..64 do
        assert {:ok, handle} = :ssh_sftp.open(channel, to_charlist(path), [:read], 2_000)
        handle
      end

    assert {:error, :failure} = :ssh_sftp.opendir(channel, to_charlist(dir), 2_000)
    assert :ok = :ssh_sftp.close(channel, hd(handles), 2_000)
    assert {:ok, _handle} = :ssh_sftp.opendir(channel, to_charlist(dir), 2_000)
  end

  @tag :tmp_dir
  test "SFTP returns large directories in batches", %{tmp_dir: dir} do
    names = for i <- 1..65, do: "file-#{i}"
    for name <- names, do: File.write!(Path.join(dir, name), "")

    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})
    assert {:ok, conn} = ssh_connect(@key_login)
    on_exit(fn -> :ssh.close(conn) end)
    assert {:ok, channel} = :ssh_sftp.start_channel(conn, timeout: 2_000)
    assert {:ok, handle} = :ssh_sftp.opendir(channel, to_charlist(dir), 2_000)

    assert {:ok, entries} = :ssh_sftp.readdir(channel, handle, 2_000)
    assert length(entries) == 64
    assert {:ok, [last]} = :ssh_sftp.readdir(channel, handle, 2_000)
    assert :eof = :ssh_sftp.readdir(channel, handle, 2_000)
    assert Enum.sort(Enum.map([last | entries], &to_string(elem(&1, 0)))) == Enum.sort(names)
  end

  test "idle timeouts reclaim connections without closing an open channel" do
    config = %{
      nerves_ssh_config()
      | daemon_option_overrides: [max_initial_idle_time: 1_000, idle_time: 250]
    }

    start_nerves_ssh!({NervesSSH, config})
    assert {:ok, unused_conn} = ssh_connect(@key_login)
    unused_ref = Process.monitor(unused_conn)

    assert {:ok, conn} = ssh_connect(@key_login)
    ref = Process.monitor(conn)
    assert {:ok, channel} = :ssh_sftp.start_channel(conn, timeout: 2_000)

    assert_receive {:DOWN, ^unused_ref, :process, ^unused_conn, _}, 5_000
    assert {:ok, _files} = :ssh_sftp.list_dir(channel, ~c".", 2_000)

    assert :ok = :ssh_sftp.stop_channel(channel)
    assert_receive {:DOWN, ^ref, :process, ^conn, _}, 5_000
  end

  @tag :has_good_sshd_exec
  @tag :tmp_dir
  test "first startup works with a newly generated host key", %{tmp_dir: system_dir} do
    config = %{nerves_ssh_config() | system_dir: system_dir, user_dir: system_dir}
    start_nerves_ssh!({NervesSSH, config})

    assert {:ok, "2", 0} == ssh_run("1 + 1", @key_login)
    assert File.regular?(Path.join(system_dir, "ssh_host_ed25519_key"))
  end

  @tag :has_good_sshd_exec
  @tag :tmp_dir
  test "startup works when the generated host key cannot be saved", %{tmp_dir: system_dir} do
    # Block writes at the key path even if the tests run as root.
    key_path = Path.join(system_dir, "ssh_host_ed25519_key")
    File.mkdir!(key_path)
    config = %{nerves_ssh_config() | system_dir: system_dir, user_dir: system_dir}
    start_nerves_ssh!({NervesSSH, config})

    assert {:ok, "2", 0} == ssh_run("1 + 1", @key_login)
    assert File.dir?(key_path)
  end

  @tag :tmp_dir
  test "failed startup exits with the daemon error", %{tmp_dir: user_dir} do
    config = %{
      nerves_ssh_config()
      | user_dir: user_dir,
        daemon_option_overrides: [max_sessions: :invalid]
    }

    assert {:ok, pid} = GenServer.start(NervesSSH, config)
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, {:ssh_daemon_error, {:error, _}}}, 2_000
  end

  @tag :has_good_sshd_exec
  test "username/password login" do
    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})
    assert {:ok, "2", 0} == ssh_run("1 + 1", @username_login)
  end

  @tag :has_good_sshd_exec
  test "password for unlisted usernames" do
    opts = %{nerves_ssh_config() | unlisted_user_password: @password_hash}
    start_nerves_ssh!({NervesSSH, opts})

    assert {:ok, "2", 0} ==
             ssh_run("1 + 1", user: ~c"anything", password: ~c"password")

    :ok = NervesSSH.add_user("anything", "specific")

    assert {:ok, "2", 0} ==
             ssh_run("1 + 1", user: ~c"anything", password: ~c"specific")

    refute {:ok, "2", 0} ==
             ssh_run("1 + 1", user: ~c"anything", password: ~c"password")
  end

  test "valid_password? uses the current credentials and the unlisted-user fallback" do
    opts = %{nerves_ssh_config() | unlisted_user_password: @password_hash}
    start_nerves_ssh!({NervesSSH, opts})

    assert NervesSSH.valid_password?("unlisted", "password")
    refute NervesSSH.valid_password?("unlisted", "wrong")
    refute NervesSSH.valid_password?("unlisted", "")

    :ok = NervesSSH.add_user("test_user", "new-password")
    assert NervesSSH.valid_password?("test_user", "new-password")
    refute NervesSSH.valid_password?("test_user", "password")
    refute NervesSSH.valid_password?(:not_running, "test_user", "new-password")
  end

  @tag :has_good_sshd_exec
  test "PBKDF2 login and runtime user updates" do
    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})

    assert {:ok, "2", 0} == ssh_run("1 + 1", @username_login)
    refute {:ok, "2", 0} == ssh_run("1 + 1", user: ~c"test_user", password: ~c"wrong")
    assert NervesSSH.configuration().user_passwords == [{"test_user", @password_hash}]

    :ok = NervesSSH.add_user(NervesSSH, "jon", "wat")
    assert {"jon", stored} = List.keyfind(NervesSSH.configuration().user_passwords, "jon", 0)
    assert String.starts_with?(stored, "pbkdf2_sha256$")
    assert {:ok, "2", 0} == ssh_run("1 + 1", user: ~c"jon", password: ~c"wat")

    :ok = NervesSSH.add_user(NervesSSH, "jon", @password_hash)
    assert {:ok, "2", 0} == ssh_run("1 + 1", user: ~c"jon", password: ~c"password")
    refute {:ok, "2", 0} == ssh_run("1 + 1", user: ~c"jon", password: ~c"wat")
  end

  @tag :tmp_dir
  test "empty and nil passwords cannot authenticate", %{tmp_dir: user_dir} do
    empty_hash = "pbkdf2_sha256$1000$salt$lPtWrz6iLl0+0bBUCFsTbKMBt12LQGyALEiUefJzh8Y="

    opts = %{
      nerves_ssh_config()
      | user_passwords: [{"empty", ""}, {"nil", nil}, {"hashed", empty_hash}],
        user_dir: user_dir,
        authorized_keys: [],
        decoded_authorized_keys: []
    }

    start_nerves_ssh!({NervesSSH, opts})

    for user <- [~c"empty", ~c"nil", ~c"hashed"] do
      assert {:error, _} = ssh_connect(user: user, password: ~c"", auth_methods: ~c"password")
    end

    for password <- [nil, ""] do
      assert_raise FunctionClauseError, fn -> NervesSSH.add_user("invalid", password) end
    end
  end

  test "plaintext in a directly constructed options struct cannot authenticate" do
    opts = %{
      nerves_ssh_config()
      | user_passwords: [{"test_user", "password"}],
        unlisted_user_password: "fallback"
    }

    start_nerves_ssh!({NervesSSH, opts})

    assert {:error, _} =
             ssh_connect(user: ~c"test_user", password: ~c"password", auth_methods: ~c"password")

    assert {:error, _} =
             ssh_connect(user: ~c"unlisted", password: ~c"fallback", auth_methods: ~c"password")

    config = NervesSSH.configuration()
    refute {"test_user", "password"} in config.user_passwords
    refute config.unlisted_user_password == "fallback"
  end

  @tag :has_good_sshd_exec
  test "can recover from sshd failure" do
    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})

    # Test we can send SSH command
    state = :sys.get_state(NervesSSH)
    assert {:ok, "2", 0} == ssh_run("1 + 1")

    # Simulate sshd failure. restart
    Process.exit(state.sshd, :kill)
    Process.sleep(800)

    # Test recovery
    new_state = :sys.get_state(NervesSSH)
    assert state.sshd != new_state.sshd

    assert {:ok, "4", 0} == ssh_run("2 + 2")
  end

  @tag :has_good_sshd_exec
  test "starting the application after terminate wasn't called" do
    # Start a server up manually to simulate terminate not being called
    # to shut down the server.
    {:ok, pid} =
      GenServer.start(
        NervesSSH,
        NervesSSH.Options.new(
          user_passwords: [{"test_user", NervesSSH.PBKDF2.hash("not_the_right_password")}],
          port: ssh_port(),
          system_dir: Path.absname("test/fixtures/system_dir"),
          user_dir: Path.absname("test/fixtures/system_dir")
        )
      )

    _ = :sys.get_state(pid)

    # Verify that the old server has started and that it won't accept
    # the test credentials.
    assert {:error, ~c"Unable to connect using the available authentication methods"} ==
             ssh_run(":started_again?")

    # Start the real server up. It should kill our old one.
    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})
    assert {:ok, ":started_again?", 0} == ssh_run(":started_again?")
  end

  @tag :has_good_sshd_exec
  test "erlang exec works" do
    options = %{nerves_ssh_config() | shell: :erlang, exec: :erlang}
    start_nerves_ssh!({NervesSSH, options})
    assert {:ok, "3", 0} == ssh_run("1 + 2.", @username_login)
  end

  @tag :has_good_sshd_exec
  test "lfe exec works" do
    start_nerves_ssh!({NervesSSH, Map.put(nerves_ssh_config(), :exec, :lfe)})
    assert {:ok, "2", 0} == ssh_run("(+ 1 1)", @username_login)
  end

  @tag :has_good_sshd_exec
  test "adding public key at runtime" do
    tmp_user_dir = "/tmp/nerves_ssh/user_dir-add_key-#{:rand.uniform(1000)}"
    File.rm_rf!(tmp_user_dir)
    on_exit(fn -> File.rm_rf!(tmp_user_dir) end)

    config = %{
      nerves_ssh_config()
      | user_dir: tmp_user_dir,
        authorized_keys: [],
        decoded_authorized_keys: []
    }

    start_nerves_ssh!({NervesSSH, config})

    assert {:error, _} = ssh_run("1 + 1", @key_login)

    NervesSSH.add_authorized_key(@ed25519_public_key)
    new_opts = NervesSSH.configuration()

    assert new_opts.authorized_keys == []
    assert new_opts.persisted_authorized_keys == [@ed25519_public_key]
    assert new_opts.decoded_authorized_keys == [@ed25519_public_key_decoded]
    assert File.exists?(Path.join(tmp_user_dir, "authorized_keys"))

    assert {:ok, "2", 0} == ssh_run("1 + 1", @key_login)
  end

  @tag :has_good_sshd_exec
  @tag :tmp_dir
  test "malformed key lines do not prevent startup or drop active sessions", %{tmp_dir: user_dir} do
    path = Path.join(user_dir, "authorized_keys")
    existing_malformed = "ssh-rsa AAAAB3NzaC1yc2E="
    original = existing_malformed <> "\n" <> @ed25519_public_key
    File.write!(path, original)

    config = %{
      nerves_ssh_config()
      | user_dir: user_dir,
        authorized_keys: [],
        decoded_authorized_keys: []
    }

    start_nerves_ssh!({NervesSSH, config})

    assert {:ok, conn} = ssh_connect(@key_login)
    on_exit(fn -> :ssh.close(conn) end)
    assert File.read!(path) == original
    assert NervesSSH.configuration().decoded_authorized_keys == [@ed25519_public_key_decoded]

    new_malformed = "ssh-ed25519 AAAA!!!notbase64"
    assert :ok = NervesSSH.add_authorized_key(new_malformed)
    assert {:ok, "2", 0} == SSHEx.run(conn, "1 + 1")

    assert NervesSSH.configuration().persisted_authorized_keys == [
             existing_malformed,
             @ed25519_public_key
           ]

    assert File.read!(path) == original

    assert :ok = NervesSSH.add_authorized_key(new_malformed <> "\n" <> @rsa_public_key)
    assert File.read!(path) == original <> "\n" <> @rsa_public_key
  end

  @tag :has_good_sshd_exec
  @tag :tmp_dir
  test "configured keys stay out of the key file across runtime updates and restart", %{
    tmp_dir: user_dir
  } do
    path = Path.join(user_dir, "authorized_keys")
    config = %{nerves_ssh_config() | user_dir: user_dir}
    start_nerves_ssh!({NervesSSH, config})

    refute File.exists?(path)
    same_key = @rsa_public_key <> " another comment"
    assert :ok = NervesSSH.add_authorized_key(same_key)
    assert :ok = NervesSSH.remove_authorized_key(@rsa_public_key)
    refute File.exists?(path)
    assert {:ok, "2", 0} == ssh_run("1 + 1", @key_login)

    assert :ok = NervesSSH.add_authorized_key(same_key <> "\n" <> @ed25519_public_key)
    assert File.read!(path) == @ed25519_public_key

    stop_supervised!(NervesSSH)
    start_nerves_ssh!({NervesSSH, config})

    opts = NervesSSH.configuration()
    assert opts.authorized_keys == [@rsa_public_key]
    assert opts.persisted_authorized_keys == [@ed25519_public_key]
    assert @ed25519_public_key_decoded in opts.decoded_authorized_keys
    assert File.read!(path) == @ed25519_public_key
  end

  @tag :has_good_sshd_exec
  @tag :tmp_dir
  test "removing a file-backed public key at runtime", %{tmp_dir: user_dir} do
    path = Path.join(user_dir, "authorized_keys")
    File.write!(path, @ed25519_public_key)

    config = %{
      nerves_ssh_config()
      | user_dir: user_dir,
        authorized_keys: [],
        decoded_authorized_keys: []
    }

    start_nerves_ssh!({NervesSSH, config})

    assert {:ok, "2", 0} == ssh_run("1 + 1", @key_login)

    NervesSSH.remove_authorized_key(@ed25519_public_key)
    new_opts = NervesSSH.configuration()

    assert new_opts.authorized_keys == []
    assert new_opts.persisted_authorized_keys == []
    assert new_opts.decoded_authorized_keys == []
    assert File.read!(path) == ""

    assert {:error, _} = ssh_run("1 + 1", @key_login)
  end

  @tag :has_good_sshd_exec
  test "adding user/password at runtime" do
    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})
    refute {:ok, "2", 0} == ssh_run("1 + 1", user: ~c"jon", password: ~c"wat")
    NervesSSH.add_user("jon", "wat")
    assert {:ok, "2", 0} == ssh_run("1 + 1", user: ~c"jon", password: ~c"wat")
  end

  @tag :has_good_sshd_exec
  test "removing user/password at runtime" do
    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})
    login = Keyword.drop(@username_login, [:user_dir])
    assert {:ok, "2", 0} == ssh_run("1 + 1", login)
    NervesSSH.remove_user("#{login[:user]}")
    refute {:ok, "2", 0} == ssh_run("1 + 1", login)
  end

  @tag :has_good_sshd_exec
  test "can start multiple named daemons" do
    config = nerves_ssh_config() |> Map.put(:name, :daemon_a)
    other_config = %{config | name: :daemon_b, port: config.port + 1}
    # start two servers, starting with identical configs, except the port
    start_nerves_ssh!(Supervisor.child_spec({NervesSSH, config}, id: :daemon_a))

    start_nerves_ssh!(Supervisor.child_spec({NervesSSH, other_config}, id: :daemon_b))

    assert {:ok, "2", 0} == ssh_run("1 + 1", @key_login)

    # login with username and password at :daemon_b
    assert {:ok, "2", 0} ==
             ssh_run("1 + 1", Keyword.put(@username_login, :port, other_config.port))

    # try to login with other user that is only added later
    refute {:ok, "2", 0} ==
             ssh_run("1 + 1", port: other_config.port, user: ~c"jon", password: ~c"wat")

    # add new user to :daemon_b
    NervesSSH.add_user(:daemon_b, "jon", "wat")

    assert {:ok, "2", 0} ==
             ssh_run("1 + 1", port: other_config.port, user: ~c"jon", password: ~c"wat")

    # :daemon_a must be unaffected
    refute {:ok, "2", 0} == ssh_run("1 + 1", user: ~c"jon", password: ~c"wat")
  end

  @tag :has_good_sshd_exec
  test "can add and remove subsystems at runtime" do
    start_nerves_ssh!({NervesSSH, nerves_ssh_config()})

    assert [{~c"fwup", _}, {~c"sftp", _}] = NervesSSH.configuration().subsystems

    # Add a subsystem
    assert :ok == NervesSSH.add_subsystem({~c"echo", {Support.EchoSubsystem, []}})

    assert {:ok, conn} = ssh_connect()
    assert {:ok, ch} = :ssh_connection.session_channel(conn, 5000)
    assert :success = :ssh_connection.subsystem(conn, ch, ~c"echo", 5000)
    :ssh_connection.send(conn, ch, 0, "hello, world")
    assert_receive {:ssh_cm, _, {:data, _, _, "hello, world"}}
    :ssh.close(conn)

    # Replace the subsystem with new options
    assert :ok ==
             NervesSSH.add_subsystem({~c"echo", {Support.EchoSubsystem, [prefix: "echo: "]}})

    assert {:ok, conn} = ssh_connect()
    assert {:ok, ch} = :ssh_connection.session_channel(conn, 5000)
    assert :success = :ssh_connection.subsystem(conn, ch, ~c"echo", 5000)
    :ssh_connection.send(conn, ch, 0, "hello, world")
    assert_receive {:ssh_cm, _, {:data, _, _, "echo: hello, world"}}
    :ssh.close(conn)

    # Remove the subsystem
    assert :ok == NervesSSH.remove_subsystem(~c"echo")
    assert {:ok, conn} = ssh_connect()
    assert {:ok, ch} = :ssh_connection.session_channel(conn, 5000)
    assert :failure = :ssh_connection.subsystem(conn, ch, ~c"echo", 5000)
    :ssh.close(conn)
  end
end
