# SPDX-FileCopyrightText: 2020 Frank Hunleth
# SPDX-FileCopyrightText: 2020 Jon Carstens
# SPDX-FileCopyrightText: 2022 Connor Rigby
# SPDX-FileCopyrightText: 2025 Ben Youngblood
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule NervesSSH.OptionsTest do
  use ExUnit.Case
  import Bitwise
  import ExUnit.CaptureLog

  alias NervesSSH.Options
  alias NervesSSH.PBKDF2

  @password_hash "pbkdf2_sha256$600000$00112233445566778899aabbccddeeff$gcP7MT74Z6xJ77jXqUSRPmhFhtWn6po5cEnG/ri+VGU="
  @rsa_public_key String.trim(File.read!("test/fixtures/good_user_dir/id_rsa.pub"))
  @rsa_public_key_decoded elem(hd(:ssh_file.decode(@rsa_public_key, :auth_keys)), 0)
  @ecdsa_public_key "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBK9UY+mjrTRdnO++HmV3TbSJkTkyR1tEqz0dITc3TD4l+WWIqvbOtUg2MN/Tg+bWtvD6aEX7/fjCGTxwe7BmaoI="
  @ecdsa_public_key_decoded elem(hd(:ssh_file.decode(@ecdsa_public_key, :auth_keys)), 0)

  defp assert_options(got, expected) do
    for option <- expected do
      assert Enum.member?(got, option)
    end
  end

  test "default options match expected" do
    opts = Options.new()
    daemon_options = Options.daemon_options(opts)

    assert opts.system_dir == "/data/nerves_ssh"
    assert opts.user_dir == "/data/nerves_ssh/default_user"
    assert opts.port == 22

    assert_options(daemon_options, [
      {:id_string, :random},
      # {:shell, {Elixir.IEx, :start, [[dot_iex_path: @dot_iex_path]]}},
      # {:exec, &start_exec/3},
      {:subsystems, [:ssh_sftpd.subsystem_spec(cwd: ~c"/", max_handles: 64, max_files: 64)]},
      {:inet, :inet6},
      {:parallel_login, true},
      {:max_sessions, 16}
    ])

    {NervesSSH.Keys, key_cb_private} = daemon_options[:key_cb]
    assert map_size(key_cb_private[:host_keys]) > 0
  end

  test "fwup subsystem can be changed" do
    subsystem = {~c"fwup", {SSHSubsystemFwup, []}}
    opts = Options.with_defaults(subsystems: [subsystem])
    assert opts.subsystems == [subsystem]
  end

  test "Options.new/1 shows user dot_iex" do
    opts = Options.new(iex_opts: [dot_iex: "/my/iex.exs"])
    assert opts.iex_opts[:dot_iex] == "/my/iex.exs"
  end

  test "authorized keys passed individually" do
    opts = Options.new(authorized_keys: [@rsa_public_key, @ecdsa_public_key])
    assert opts.decoded_authorized_keys == [@rsa_public_key_decoded, @ecdsa_public_key_decoded]
  end

  test "authorized keys as one string" do
    opts = Options.new(authorized_keys: [@rsa_public_key <> "\n" <> @ecdsa_public_key])
    assert opts.decoded_authorized_keys == [@rsa_public_key_decoded, @ecdsa_public_key_decoded]
  end

  test "decodes an ECDSA P-384 authorized key" do
    key = File.read!("test/fixtures/id_ecdsa_p384.pub")
    opts = Options.new(authorized_keys: [key])

    assert [{{:ECPoint, <<4, _::binary-size(96)>>}, {:namedCurve, {1, 3, 132, 0, 34}}}] =
             opts.decoded_authorized_keys
  end

  test "decodes an ECDSA P-521 authorized key" do
    key = File.read!("test/fixtures/id_ecdsa_p521.pub")
    opts = Options.new(authorized_keys: [key])

    assert [{{:ECPoint, <<4, _::binary-size(132)>>}, {:namedCurve, {1, 3, 132, 0, 35}}}] =
             opts.decoded_authorized_keys
  end

  test "unsupported OpenSSH ML-DSA keys do not prevent decoding supported keys" do
    hybrid_key = File.read!("test/fixtures/id_mldsa44_ed25519.pub")
    opts = Options.new(authorized_keys: [hybrid_key <> @rsa_public_key])

    assert opts.decoded_authorized_keys == [@rsa_public_key_decoded]
  end

  test "malformed configured key lines are preserved without hiding valid keys" do
    input =
      Enum.join(
        [
          "# keep this comment",
          "",
          "ssh-ed25519 AAAA!!!notbase64",
          @rsa_public_key,
          "ssh-rsa AAAAB3NzaC1yc2E=",
          "ssh-ed25519 " <> Base.encode64("not a key"),
          @ecdsa_public_key
        ],
        "\n"
      )

    assert capture_log(fn ->
             opts = Options.new(authorized_keys: [input])
             assert opts.authorized_keys == [input]

             assert opts.decoded_authorized_keys == [
                      @rsa_public_key_decoded,
                      @ecdsa_public_key_decoded
                    ]
           end) =~ "Skipping malformed authorized key"
  end

  test "add authorized keys" do
    opts = Options.new()
    assert opts.authorized_keys == []

    added =
      opts
      |> Options.add_authorized_key(@rsa_public_key)
      |> Options.add_authorized_key(@ecdsa_public_key)

    assert added.authorized_keys == []
    assert added.persisted_authorized_keys == [@rsa_public_key, @ecdsa_public_key]
    assert added.decoded_authorized_keys == [@rsa_public_key_decoded, @ecdsa_public_key_decoded]
  end

  test "removing a file-backed copy does not revoke a configured key" do
    opts =
      Options.new(
        authorized_keys: [@rsa_public_key],
        persisted_authorized_keys: [@rsa_public_key, @ecdsa_public_key]
      )

    removed = Options.remove_authorized_key(opts, @rsa_public_key)

    assert removed.authorized_keys == [@rsa_public_key]
    assert removed.persisted_authorized_keys == [@ecdsa_public_key]
    assert removed.decoded_authorized_keys == [@rsa_public_key_decoded, @ecdsa_public_key_decoded]
  end

  test "load authorized keys from file" do
    opts =
      Options.new(user_dir: "test/fixtures/system_dir")
      |> Options.load_authorized_keys()

    assert opts.authorized_keys == []
    assert opts.persisted_authorized_keys == [@rsa_public_key]
    assert opts.decoded_authorized_keys == [@rsa_public_key_decoded]
  end

  @tag :tmp_dir
  test "can save authorized_keys to file", %{tmp_dir: user_dir} do
    authorized_keys = Path.join(user_dir, "authorized_keys")

    opts = %Options{
      user_dir: user_dir,
      authorized_keys: [@ecdsa_public_key],
      persisted_authorized_keys: [@rsa_public_key]
    }

    assert :ok = Options.save_authorized_keys(opts)
    assert File.read!(authorized_keys) == @rsa_public_key
  end

  @tag :tmp_dir
  test "username/passwords turn on the pwdfun option", %{tmp_dir: user_dir} do
    opts =
      Options.new(
        name: {:global, {__MODULE__, make_ref()}},
        port: 0,
        user_dir: user_dir,
        system_dir: Path.absname("test/fixtures/system_dir"),
        user_passwords: [{"alice", @password_hash}, {"bob", "1234"}],
        unlisted_user_password: PBKDF2.hash("secret")
      )

    pid = start_supervised!({NervesSSH, opts})
    _ = :sys.get_state(pid)
    daemon_options = Options.daemon_options(opts)

    fun = daemon_options[:pwdfun]
    assert is_function(fun, 4)

    # Check that the username and passwords actually work
    ip_port = {{1, 2, 3, 4}, 22}

    # Success cases
    assert true == fun.(~c"alice", ~c"password", ip_port, :undefined)
    assert true == fun.(~c"anyone", ~c"secret", ip_port, :undefined)
    assert {false, 2} == fun.(~c"alice", ~c"secret", ip_port, 1)

    # Retry or failure cases
    assert {false, 1} == fun.(~c"bob", ~c"1234", ip_port, :undefined)
    assert {false, 1} == fun.(~c"bob", ~c"secret", ip_port, :undefined)
    assert {false, 1} == fun.(~c"alice", ~c"nope", ip_port, :undefined)
    assert {false, 1} == fun.(~c"alice", List.duplicate(?a, 6000), ip_port, :undefined)
    assert :disconnect == fun.(~c"alice", ~c"nope", ip_port, 3)
  end

  test "malformed user password options do not prevent startup" do
    assert Options.new(user_passwords: "invalid").user_passwords == []
    assert Options.new(user_passwords: [:invalid]).user_passwords == []
    assert Options.new(unlisted_user_password: nil).unlisted_user_password == nil
    assert Options.new(unlisted_user_password: :invalid).unlisted_user_password == nil

    opts = Options.new(user_passwords: "invalid", unlisted_user_password: @password_hash)
    assert opts.user_passwords == []
    assert opts.unlisted_user_password == @password_hash

    assert [{"alice", @password_hash}] ==
             Options.new(
               user_passwords: [
                 {"alice", @password_hash},
                 {:bob, "password"},
                 {"eve", nil},
                 {"mallory", 123}
               ]
             ).user_passwords

    opts = Options.new(unlisted_user_password: "secret")
    refute opts.unlisted_user_password == "secret"
    refute PBKDF2.verify?(opts.unlisted_user_password, "secret")
  end

  test "adding user/password to options" do
    opts = Options.new()

    assert opts.user_passwords == []

    updated = Options.add_user(opts, "jon", "wat")

    assert [{"jon", jon}] = updated.user_passwords
    assert PBKDF2.verify?(jon, "wat")
    refute jon == "wat"

    assert_raise FunctionClauseError, fn -> Options.add_user(opts, "frank", "") end
  end

  test "removing user from options" do
    opts = Options.new(user_passwords: [{"howdy", @password_hash}])

    assert Options.remove_user(opts, "howdy").user_passwords == []
  end

  test "adding daemon options" do
    opts = Options.new(daemon_option_overrides: [my_option: 1])
    daemon_options = Options.daemon_options(opts)

    assert daemon_options[:my_option] == 1
  end

  test "overriding daemon options" do
    # First check that the default is still inet6
    opts = Options.new()
    daemon_options = Options.daemon_options(opts)
    assert daemon_options[:inet] == :inet6

    # Now check that it can be overridden.
    opts =
      Options.new(daemon_option_overrides: [inet: :inet, parallel_login: false, max_sessions: 4])

    daemon_options = Options.daemon_options(opts)

    assert_options(daemon_options, inet: :inet, parallel_login: false, max_sessions: 4)
  end

  test "sanitizing out bad subsystems" do
    opts = Options.new(subsystems: ["hello"]) |> Options.sanitize()
    daemon_options = Options.daemon_options(opts)
    assert daemon_options[:subsystems] == []
  end

  test "sanitizing dot_iex" do
    # CI will try multiple Elixir versions. Check that correct `:dot_iex`/`:dot_iex_path` option is
    # used regardless to what was specified in the config.
    {good_opt, bad_opt} =
      if Version.match?(System.version(), ">= 1.18.0"),
        do: {:dot_iex, :dot_iex_path},
        else: {:dot_iex_path, :dot_iex}

    dot_iex_path = Path.expand("test/fixtures/iex.exs")

    # Try specifying the option one way
    opts = Options.new(iex_opts: [dot_iex: dot_iex_path]) |> Options.sanitize()
    assert opts.iex_opts[good_opt] == dot_iex_path
    assert opts.iex_opts[bad_opt] == nil

    # Try the other way
    opts = Options.new(iex_opts: [dot_iex_path: dot_iex_path]) |> Options.sanitize()
    assert opts.iex_opts[good_opt] == dot_iex_path
    assert opts.iex_opts[bad_opt] == nil
  end

  test "defaults don't need sanitization" do
    opts = Options.new()

    assert opts == Options.sanitize(opts)
  end

  test "mfa options are converted to function references" do
    app_environment = [
      daemon_option_overrides: [
        pwdfun: {__MODULE__, :test_fun, 2},
        auth_method_kb_interactive_data: {__MODULE__, :test_fun, 3}
      ]
    ]

    opts = Options.with_defaults(app_environment)

    assert opts.daemon_option_overrides[:pwdfun].(1, 2) == 2
    assert opts.daemon_option_overrides[:auth_method_kb_interactive_data].(1, 2, 3) == 3
  end

  @spec test_fun(any(), any()) :: 2
  def test_fun(_, _), do: 2
  @spec test_fun(any(), any(), any()) :: 3
  def test_fun(_, _, _), do: 3

  describe "system host keys" do
    @describetag :tmp_dir

    setup %{tmp_dir: tmp_dir}, do: [sys_dir: String.to_charlist(tmp_dir)]

    test "generates and persists a P-521 host key by default", %{sys_dir: sys_dir} do
      daemon_opts = Options.daemon_options(Options.new(system_dir: sys_dir))
      {NervesSSH.Keys, key_cb_private} = daemon_opts[:key_cb]

      assert %{:"ecdsa-sha2-nistp521" => key} = key_cb_private[:host_keys]

      key_path = Path.join(sys_dir, "ssh_host_ecdsa_key")
      assert (File.stat!(key_path).mode &&& 0o777) == 0o600
      assert {:ok, ^key} = :ssh_file.host_key(:"ecdsa-sha2-nistp521", daemon_opts)
    end

    test "replaces a corrupt ECDSA key with P-384 when P-521 is disabled", %{sys_dir: sys_dir} do
      File.write!(Path.join(sys_dir, "ssh_host_ecdsa_key"), "this is a bad key")

      daemon_opts =
        Options.new(
          system_dir: sys_dir,
          daemon_option_overrides: [
            modify_algorithms: [rm: [public_key: [:"ecdsa-sha2-nistp521"]]]
          ]
        )
        |> Options.daemon_options()

      {NervesSSH.Keys, key_cb_private} = daemon_opts[:key_cb]

      assert %{:"ecdsa-sha2-nistp384" => key} = key_cb_private[:host_keys]
      assert {:ok, ^key} = :ssh_file.host_key(:"ecdsa-sha2-nistp384", daemon_opts)
    end

    test "reuses an existing Ed25519 host key rather than generating P-521", %{sys_dir: sys_dir} do
      File.cp!(
        "test/fixtures/system_dir/ssh_host_ed25519_key",
        Path.join(sys_dir, "ssh_host_ed25519_key")
      )

      daemon_opts = Options.daemon_options(Options.new(system_dir: sys_dir))
      {NervesSSH.Keys, key_cb_private} = daemon_opts[:key_cb]

      assert {:ok, key} = :ssh_file.host_key(:"ssh-ed25519", daemon_opts)
      assert key_cb_private[:host_keys] == %{:"ssh-ed25519" => key}
      refute File.exists?(Path.join(sys_dir, "ssh_host_ecdsa_key"))
    end

    test "falls back to a 2048-bit RSA host key when P-521 and P-384 are disabled", %{
      sys_dir: sys_dir
    } do
      daemon_opts =
        Options.new(
          system_dir: sys_dir,
          daemon_option_overrides: [
            modify_algorithms: [
              rm: [public_key: [:"ecdsa-sha2-nistp521", :"ecdsa-sha2-nistp384"]]
            ]
          ]
        )
        |> Options.daemon_options()

      {NervesSSH.Keys, key_cb_private} = daemon_opts[:key_cb]

      assert %{:"rsa-sha2-512" => key, :"rsa-sha2-256" => key} = key_cb_private[:host_keys]
      assert <<1::1, _::2047>> = :binary.encode_unsigned(elem(key, 2))
      assert {:ok, ^key} = :ssh_file.host_key(:"rsa-sha2-512", daemon_opts)
    end

    test "replaces a corrupt RSA host key when only rsa-sha2-256 is enabled", %{sys_dir: sys_dir} do
      File.write!(Path.join(sys_dir, "ssh_host_rsa_key"), "this is a bad key")

      daemon_opts =
        Options.new(
          system_dir: sys_dir,
          daemon_option_overrides: [preferred_algorithms: [public_key: [:"rsa-sha2-256"]]]
        )
        |> Options.daemon_options()

      {NervesSSH.Keys, key_cb_private} = daemon_opts[:key_cb]

      assert {:ok, key} = :ssh_file.host_key(:"rsa-sha2-256", daemon_opts)
      assert key_cb_private[:host_keys] == %{:"rsa-sha2-256" => key}
    end

    test "prefers P-256 to Ed25519 when only those two algorithms are enabled", %{
      sys_dir: sys_dir
    } do
      daemon_opts =
        Options.new(
          system_dir: sys_dir,
          daemon_option_overrides: [
            preferred_algorithms: [public_key: [:"ssh-ed25519", :"ecdsa-sha2-nistp256"]]
          ]
        )
        |> Options.daemon_options()

      {NervesSSH.Keys, key_cb_private} = daemon_opts[:key_cb]

      assert {:ok, key} = :ssh_file.host_key(:"ecdsa-sha2-nistp256", daemon_opts)
      assert key_cb_private[:host_keys] == %{:"ecdsa-sha2-nistp256" => key}
    end

    test "prefers Ed448 to Ed25519 when only those two algorithms are enabled", %{
      sys_dir: sys_dir
    } do
      daemon_opts =
        Options.new(
          system_dir: sys_dir,
          daemon_option_overrides: [
            preferred_algorithms: [public_key: [:"ssh-ed25519", :"ssh-ed448"]]
          ]
        )
        |> Options.daemon_options()

      {NervesSSH.Keys, key_cb_private} = daemon_opts[:key_cb]

      assert %{:"ssh-ed448" => key} = key_cb_private[:host_keys]
      assert {:ok, reloaded_key} = :ssh_file.host_key(:"ssh-ed448", daemon_opts)
      assert elem(reloaded_key, 4) == elem(key, 4)
    end

    test "generates and persists an Ed448 host key when only Ed448 is enabled", %{
      sys_dir: sys_dir
    } do
      daemon_opts =
        Options.new(
          system_dir: sys_dir,
          daemon_option_overrides: [preferred_algorithms: [public_key: [:"ssh-ed448"]]]
        )
        |> Options.daemon_options()

      {NervesSSH.Keys, key_cb_private} = daemon_opts[:key_cb]

      assert %{:"ssh-ed448" => key} = key_cb_private[:host_keys]
      assert {:ok, reloaded_key} = :ssh_file.host_key(:"ssh-ed448", daemon_opts)
      assert elem(reloaded_key, 2) == elem(key, 2)
      assert elem(reloaded_key, 4) == elem(key, 4)
    end

    test "raises when no host key can be loaded or generated", %{sys_dir: sys_dir} do
      opts =
        Options.new(
          system_dir: sys_dir,
          daemon_option_overrides: [preferred_algorithms: [public_key: [:"ssh-dss"]]]
        )

      assert_raise RuntimeError, ~r/No usable SSH host key found/, fn ->
        Options.daemon_options(opts)
      end
    end
  end

  test "system and user dirs default to /tmp when not existing" do
    sys = "/tmp/some-system"
    user = "/tmp/some-user"
    File.touch(sys)
    File.touch(user)
    opts = Options.new(system_dir: sys, user_dir: user)
    daemon_options = Options.daemon_options(opts)

    assert_options(daemon_options, [
      {:system_dir, ~c"/tmp/nerves_ssh/tmp/some-system"},
      {:user_dir, ~c"/tmp/nerves_ssh/tmp/some-user"}
    ])
  end

  test "add/remove subsystems" do
    opts = Options.new()

    # Add a subsystem
    sftp_subsystem = {~c"sftp", {:ssh_sftpd, [cwd: ~c"/"]}}
    opts = Options.add_subsystem(opts, sftp_subsystem)
    assert opts.subsystems == [sftp_subsystem]

    # Add with different options
    sftp_subsystem = {~c"sftp", {:ssh_sftpd, [cwd: ~c"/tmp"]}}
    opts = Options.add_subsystem(opts, sftp_subsystem)
    assert opts.subsystems == [sftp_subsystem]

    # Add a different subsystem
    fwup_subsystem = {~c"fwup", SSHSubsystemFwup.subsystem_spec()}
    opts = Options.add_subsystem(opts, fwup_subsystem)
    assert opts.subsystems == [fwup_subsystem, sftp_subsystem]

    # Remove a subsystem
    opts = Options.remove_subsystem(opts, ~c"sftp")
    assert opts.subsystems == [fwup_subsystem]
  end
end
