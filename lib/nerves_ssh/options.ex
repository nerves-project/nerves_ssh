# SPDX-FileCopyrightText: 2020 Frank Hunleth
# SPDX-FileCopyrightText: 2020 Jon Carstens
# SPDX-FileCopyrightText: 2022 Connor Rigby
# SPDX-FileCopyrightText: 2022 Steffen Deusch
# SPDX-FileCopyrightText: 2025 Ben Youngblood
# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule NervesSSH.Options do
  @moduledoc """
  Defines option for running the SSH daemon.

  The following modifiable fields are available:

  * `:name` - a name used to reference the NervesSSH-managed SSH daemon. Defaults to `NervesSSH`.
  * `:authorized_keys` - a list of SSH authorized key strings that are not persisted
  * `:port` - the TCP port to use for the SSH daemon. Defaults to `22`.
  * `:subsystems` - a list of [SSH subsystems specs](https://erlang.org/doc/man/ssh.html#type-subsystem_spec) to start. Defaults to SFTP and `ssh_subsystem_fwup`
  * `:user_dir` - where to find authorized_keys file
  * `:system_dir` - where to find host keys
  * `:shell` - the language of the shell (`:elixir`, `:erlang`, `:lfe` or `:disabled`). Defaults to `:elixir`.
  * `:exec` - the language to use for commands sent over ssh (`:elixir`, `:erlang`, or `:disabled`). Defaults to `:elixir`.
  * `:iex_opts` - additional options to use when starting up IEx
  * `:user_passwords` - a list of `{username, PBKDF2-SHA256 hash}` tuples
  * `:unlisted_user_password` - a PBKDF2-SHA256 hash for usernames not in `:user_passwords`
  * `:daemon_option_overrides` - additional options to pass to `:ssh.daemon/2`. These take precedence and are unchecked. Be careful using this since it can break other options.

  The following fields are read-only:

  * `:decoded_authorized_keys` - a list of decoded SSH keys from all sources
  * `:persisted_authorized_keys` - a list of SSH authorized keys from the authorized_keys file
  """

  alias Nerves.Runtime.KV
  alias NervesSSH.PBKDF2

  require Logger
  require Record

  Record.defrecordp(
    :ec_private_key,
    :ECPrivateKey,
    Record.extract(:ECPrivateKey, from_lib: "public_key/include/public_key.hrl")
  )

  if Version.match?(System.version(), ">= 1.18.0") do
    @dot_iex_option :dot_iex
  else
    @dot_iex_option :dot_iex_path
  end

  @type language :: :elixir | :erlang | :lfe | :disabled

  @type t :: %__MODULE__{
          name: GenServer.name(),
          authorized_keys: [String.t()],
          persisted_authorized_keys: [String.t()],
          decoded_authorized_keys: [:public_key.public_key()],
          user_passwords: [{String.t(), String.t()}],
          unlisted_user_password: String.t() | nil,
          port: non_neg_integer(),
          subsystems: [:ssh.subsystem_spec()],
          system_dir: Path.t(),
          user_dir: Path.t(),
          shell: language(),
          exec: language(),
          iex_opts: keyword(),
          daemon_option_overrides: keyword()
        }

  defstruct name: NervesSSH,
            authorized_keys: [],
            persisted_authorized_keys: [],
            decoded_authorized_keys: [],
            user_passwords: [],
            unlisted_user_password: nil,
            port: 22,
            subsystems: [:ssh_sftpd.subsystem_spec(cwd: ~c"/", max_handles: 64, max_files: 64)],
            system_dir: "/data/nerves_ssh",
            user_dir: "/data/nerves_ssh/default_user",
            shell: :elixir,
            exec: :elixir,
            iex_opts: [{@dot_iex_option, Path.expand(".iex.exs")}],
            daemon_option_overrides: []

  @doc """
  Convert keyword options to the NervesSSH.Options
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    # if a key is present with nil value, the default will
    # not be applied in the struct. So remove keys that
    # have a nil value so defaults get set appropriately
    opts = Enum.reject(opts, fn {_k, v} -> is_nil(v) end)

    struct(__MODULE__, opts)
    |> decode_authorized_keys()
    |> normalize()
  end

  @doc """
  Normalize options
  """
  @spec normalize(t()) :: t()
  def normalize(%__MODULE__{} = opts) do
    opts
    |> normalize_user_passwords()
    |> normalize_unlisted_password()
  end

  defp normalize_user_passwords(%{user_passwords: user_passwords} = opts)
       when is_list(user_passwords) do
    passwords =
      for {user, password} <- opts.user_passwords,
          is_binary(user),
          is_binary(password) do
        # Keep the username listed so an invalid password cannot enable fallback.
        {user, PBKDF2.normalize_hash(password)}
      end

    %{opts | user_passwords: passwords}
  end

  defp normalize_user_passwords(opts) do
    %{opts | user_passwords: []}
  end

  defp normalize_unlisted_password(%{unlisted_user_password: password} = opts)
       when is_binary(password) do
    %{opts | unlisted_user_password: PBKDF2.normalize_hash(password)}
  end

  defp normalize_unlisted_password(opts) do
    %{opts | unlisted_user_password: nil}
  end

  @doc """
  Create a new NervesSSH.Options and fill in defaults
  """
  @spec with_defaults(keyword()) :: t()
  def with_defaults(opts \\ []) do
    opts
    |> new()
    |> maybe_add_fwup_subsystem()
    |> sanitize()
  end

  @doc """
  Return :ssh.daemon_options()
  """
  @spec daemon_options(t()) :: :ssh.daemon_options()
  def daemon_options(%__MODULE__{} = opts) do
    (base_opts() ++
       subsystem_opts(opts) ++
       shell_opts(opts) ++
       exec_opts(opts) ++
       authentication_daemon_opts(opts) ++
       key_cb_opts(opts) ++
       user_passwords_opts(opts))
    |> Keyword.merge(opts.daemon_option_overrides)
    |> load_or_create_host_keys()
  end

  @doc """
  Add a file-backed authorized key unless it is already configured
  """
  @spec add_authorized_key(t(), String.t()) :: t()
  def add_authorized_key(%__MODULE__{} = opts, text) do
    configured_keys = decode_keys(opts.authorized_keys)

    new_keys =
      for line <- :binary.split(text, "\n", [:global]),
          [key] <- [safe_authorized_key_decode(line)],
          key not in configured_keys,
          do: line

    if new_keys != [] do
      update_in(opts.persisted_authorized_keys, &Enum.uniq(&1 ++ new_keys))
      |> decode_authorized_keys()
    else
      opts
    end
  end

  @doc """
  Remove a file-backed authorized key
  """
  @spec remove_authorized_key(t(), String.t()) :: t()
  def remove_authorized_key(%__MODULE__{} = opts, key) do
    %{opts | decoded_authorized_keys: []}
    |> Map.update!(:persisted_authorized_keys, &for(k <- &1, k != key, do: k))
    |> decode_authorized_keys()
  end

  @doc """
  Add a subsystem
  """
  @spec add_subsystem(t(), :ssh.subsystem_spec()) :: t()
  def add_subsystem(%__MODULE__{} = opts, subsystem_spec) do
    %{opts | subsystems: Enum.uniq_by([subsystem_spec | opts.subsystems], &elem(&1, 0))}
  end

  @doc """
  Remove a subsystem
  """
  @spec remove_subsystem(t(), charlist()) :: t()
  def remove_subsystem(%__MODULE__{} = opts, subsystem_name) do
    %{opts | subsystems: Enum.reject(opts.subsystems, &(elem(&1, 0) == subsystem_name))}
  end

  @doc """
  Load authorized keys from the authorized_keys file
  """
  @spec load_authorized_keys(t()) :: t()
  def load_authorized_keys(%__MODULE__{} = opts) do
    case File.read(authorized_keys_path(opts)) do
      {:ok, str} ->
        from_file = String.split(str, "\n", trim: true)

        update_in(opts.persisted_authorized_keys, &Enum.uniq(&1 ++ from_file))
        |> decode_authorized_keys()

      {:error, err} ->
        # We only care about the error if the file actually exists
        if err != :enoent,
          do: Logger.error("[NervesSSH] Failed to read authorized_keys file: #{err}")

        opts
    end
  end

  @doc """
  Decode the authorized keys into Erlang public key format
  """
  @spec decode_authorized_keys(t()) :: t()
  def decode_authorized_keys(%__MODULE__{} = opts) do
    keys = decode_keys(opts.authorized_keys ++ opts.persisted_authorized_keys)

    update_in(opts.decoded_authorized_keys, &Enum.uniq(&1 ++ keys))
  end

  defp decode_keys(entries) do
    entries
    |> Enum.flat_map(&:binary.split(&1, "\n", [:global]))
    |> Enum.flat_map(&safe_authorized_key_decode/1)
  end

  defp safe_authorized_key_decode(line) do
    case :ssh_file.decode(line, :auth_keys) do
      [{key, _} | _] -> [key]
      _ -> []
    end
  rescue
    _ ->
      Logger.warning("[NervesSSH] Skipping malformed authorized key")
      []
  end

  @doc """
  Save only file-backed keys to the authorized_keys file
  """
  @spec save_authorized_keys(t()) :: :ok | {:error, File.posix()}
  def save_authorized_keys(%__MODULE__{} = opts) do
    kpath = authorized_keys_path(opts)

    with :ok <- File.mkdir_p(Path.dirname(kpath)) do
      formatted = Enum.join(opts.persisted_authorized_keys, "\n")
      File.write(kpath, formatted)
    end
  end

  @doc """
  Add user credential to SSH options
  """
  @spec add_user(t(), String.t(), nonempty_binary()) :: t()
  def add_user(%__MODULE__{} = opts, user, password)
      when is_binary(user) and is_binary(password) and byte_size(password) > 0 do
    hash = PBKDF2.normalize(password)
    update_in(opts.user_passwords, &Enum.uniq_by([{user, hash} | &1], fn {u, _} -> u end))
  end

  @doc """
  Remove user credential from SSH options
  """
  @spec remove_user(t(), String.t()) :: t()
  def remove_user(%__MODULE__{} = opts, user) do
    update_in(opts.user_passwords, &for({u, _} = k <- &1, u != user, do: k))
  end

  defp base_opts() do
    [
      inet: :inet6,
      # Don't give away our SSH stack
      id_string: :random,
      # Parallel login reduces ability for stalled sessions locking legit users out
      parallel_login: true,
      # Cap sessions to limit max resource usage
      max_sessions: 16,
      max_channels: 8,
      hello_timeout: 10_000,
      negotiation_timeout: 60_000,
      max_initial_idle_time: 60_000,
      idle_time: 300_000,
      modify_algorithms: [
        rm: [
          kex: [
            :"diffie-hellman-group-exchange-sha256",
            :"ecdh-sha2-nistp384",
            :"ecdh-sha2-nistp521",
            :"ecdh-sha2-nistp256"
          ],
          cipher: [
            client2server: [
              :"aes256-cbc",
              :"aes192-cbc",
              :"aes128-cbc",
              :"3des-cbc"
            ],
            server2client: [
              :"aes256-cbc",
              :"aes192-cbc",
              :"aes128-cbc",
              :"3des-cbc"
            ]
          ],
          mac: [
            client2server: [
              :"hmac-sha2-256",
              :"hmac-sha1-etm@openssh.com",
              :"hmac-sha1"
            ],
            server2client: [
              :"hmac-sha2-256",
              :"hmac-sha1-etm@openssh.com",
              :"hmac-sha1"
            ]
          ]
        ]
      ]
    ]
  end

  if Version.match?(System.version(), ">= 1.17.0") do
    defp shell_opts(%{shell: :elixir, iex_opts: iex_opts}),
      do: [{:shell, {:iex, :start, [iex_opts, {:elixir_utils, :noop, []}]}}]
  else
    defp shell_opts(%{shell: :elixir, iex_opts: iex_opts}),
      do: [{:shell, {Elixir.IEx, :start, [iex_opts]}}]
  end

  defp shell_opts(%{shell: :erlang}), do: []
  defp shell_opts(%{shell: :lfe}), do: [{:shell, {:lfe_shell, :start, []}}]
  defp shell_opts(%{shell: :disabled}), do: [shell: :disabled]

  defp exec_opts(%{exec: :elixir}), do: [exec: {:direct, &NervesSSH.Exec.run_elixir/1}]
  defp exec_opts(%{exec: :lfe}), do: [exec: {:direct, &NervesSSH.Exec.run_lfe/1}]
  defp exec_opts(%{exec: :disabled}), do: [exec: :disabled]

  @otp System.otp_release() |> Integer.parse() |> elem(0)
  if @otp >= 29 do
    # See https://github.com/erlang/otp/commit/edbbaf82f47f63dbe9558a7683b6083f080b3b78
    # for the update that made this explicit.
    defp exec_opts(%{exec: :erlang}), do: [exec: :erlang_eval]
  else
    defp exec_opts(%{exec: :erlang}), do: []
  end

  defp key_cb_opts(opts), do: [key_cb: {NervesSSH.Keys, name: opts.name}]

  defp user_passwords_opts(opts) do
    [
      # https://www.erlang.org/doc/man/ssh.html#type-pwdfun_4
      pwdfun: fn user, password, peer_address, state ->
        NervesSSH.UserPasswords.check(opts.name, user, password, peer_address, state)
      end
    ]
  end

  defp authentication_daemon_opts(opts) do
    [system_dir: safe_dir(opts.system_dir), user_dir: safe_dir(opts.user_dir)]
  end

  defp safe_dir(dir) do
    case File.mkdir_p(dir) do
      :ok ->
        to_charlist(dir)

      {:error, err} ->
        tmp = Path.join("/tmp/nerves_ssh", dir)
        _ = File.mkdir_p(tmp)
        Logger.warning("[NervesSSH] File error #{inspect(err)} for #{dir} - Using #{tmp}")
        to_charlist(tmp)
    end
  end

  defp subsystem_opts(opts) do
    [subsystems: opts.subsystems]
  end

  @doc """
  Go through the options and fix anything that might crash

  The goal is to make options "always work" since it is painful to
  debug typo's, etc. that cause the ssh daemon to not start.
  """
  @spec sanitize(t()) :: t()
  def sanitize(opts) do
    safe_subsystems = Enum.filter(opts.subsystems, &valid_subsystem?/1)

    # Normalizes :dot_iex or :dot_iex_path usage to match Elixir version
    safe_dot_iex = validate_dot_iex(opts.iex_opts[:dot_iex] || opts.iex_opts[:dot_iex_path])

    safe_iex_opts =
      opts.iex_opts
      |> Keyword.drop([:dot_iex, :dot_iex_path])
      |> Keyword.put(@dot_iex_option, safe_dot_iex)

    # Normalize MFAs in the daemon overrides to be function references.
    # MFAs are needed in OTP 28 since function refs sometimes give errors when
    # part of the application config.
    safe_daemon_option_overrides = Enum.map(opts.daemon_option_overrides, &mfa_to_fn/1)

    %{
      opts
      | subsystems: safe_subsystems,
        iex_opts: safe_iex_opts,
        daemon_option_overrides: safe_daemon_option_overrides
    }
  end

  defp mfa_to_fn({k, {m, f, a}}), do: {k, Function.capture(m, f, a)}
  defp mfa_to_fn(other), do: other

  defp validate_dot_iex(path) do
    [path, ".iex.exs", "~/.iex.exs", "/etc/iex.exs"]
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&Path.expand/1)
    |> Enum.find("", &File.regular?/1)
  end

  defp valid_subsystem?({name, {mod, args}})
       when is_list(name) and is_atom(mod) and is_list(args) do
    List.ascii_printable?(name)
  end

  defp valid_subsystem?(_), do: false

  defp maybe_add_fwup_subsystem(opts) do
    found =
      Enum.find(opts.subsystems, fn
        {~c"fwup", _} -> true
        _ -> false
      end)

    if found do
      opts
    else
      devpath = KV.get("nerves_fw_devpath")
      new_subsystems = [SSHSubsystemFwup.subsystem_spec(devpath: devpath) | opts.subsystems]
      %{opts | subsystems: new_subsystems}
    end
  end

  defp load_or_create_host_keys(daemon_opts) do
    algs = available_and_supported_algorithms(daemon_opts)

    load_host_keys(algs, daemon_opts)
    |> maybe_create_host_key(algs, daemon_opts)
    |> maybe_set_host_keys(daemon_opts)
  end

  defp available_and_supported_algorithms(daemon_opts) do
    # For now, we just want the final scrubbed list of algorithms the server
    # can use based on ours and the users definitions, so we take those out of
    # our daemon options and run through the Erlang functions to resolve them
    # for us, ignoring all other options If the other options are "Bad", we
    # want :ssh to handle it later but not prevent our progress here
    filtered =
      Keyword.take(daemon_opts, [:modify_algorithms, :preferred_algorithms, :pref_public_key_algs])

    # Only the algorithm options matter here. Without a `:pwdfun`, OTP's
    # ssh_options adds a "fake password checker" to server options in some
    # Erlang versions. This runs crypto:pbkdf2_hmac/5 with a high iteration
    # count. See https://github.com/erlang/otp/pull/11907.
    filtered = Keyword.put(filtered, :pwdfun, fn _user, _password -> false end)

    ssh_opts = :ssh_options.handle_options(:server, filtered)

    # This represents the logic in :ssh_connection_handler.available_hkey_algorithms/2.
    # It is replicated here to leave the result as atoms and to skip the file
    # read check that happens so we can do it later on.
    supported = :ssh_transport.supported_algorithms(:public_key)
    preferred = ssh_opts.preferred_algorithms[:public_key]
    not_supported = preferred -- supported
    preferred -- not_supported
  end

  defp load_host_keys(available_algorithms, daemon_opts) do
    for alg <- available_algorithms,
        r = :ssh_file.host_key(alg, daemon_opts),
        match?({:ok, _}, r),
        into: %{},
        do: {alg, elem(r, 1)}
  end

  defp maybe_create_host_key(keys, _, _) when map_size(keys) > 0, do: keys

  defp maybe_create_host_key(_, available_algs, daemon_opts) do
    {filename, params, algs} = preferred_host_spec(available_algs)
    key = :public_key.generate_key(params)
    attempt_host_key_write(daemon_opts, filename, key)
    for a <- algs, into: %{}, do: {a, key}
  end

  defp maybe_set_host_keys(host_keys, daemon_options) do
    case daemon_options[:key_cb] do
      nil ->
        daemon_options

      {mod, opts} ->
        Keyword.put(daemon_options, :key_cb, {mod, put_in(opts, [:host_keys], host_keys)})

      mod ->
        Keyword.put(daemon_options, :key_cb, {mod, [host_keys: host_keys]})
    end
  end

  defp preferred_host_spec(algs) do
    rsa_algs = Enum.filter([:"rsa-sha2-512", :"rsa-sha2-256", :"ssh-rsa"], &(&1 in algs))

    # Per NSA/NIST guidance, avoid using ED25519 and P256
    cond do
      :"ecdsa-sha2-nistp521" in algs ->
        {"ssh_host_ecdsa_key", {:namedCurve, :secp521r1}, [:"ecdsa-sha2-nistp521"]}

      :"ecdsa-sha2-nistp384" in algs ->
        {"ssh_host_ecdsa_key", {:namedCurve, :secp384r1}, [:"ecdsa-sha2-nistp384"]}

      rsa_algs != [] ->
        {"ssh_host_rsa_key", {:rsa, 2048, 65537}, rsa_algs}

      :"ssh-ed448" in algs ->
        {"ssh_host_ed448_key", {:namedCurve, :ed448}, [:"ssh-ed448"]}

      :"ecdsa-sha2-nistp256" in algs ->
        {"ssh_host_ecdsa_key", {:namedCurve, :secp256r1}, [:"ecdsa-sha2-nistp256"]}

      :"ssh-ed25519" in algs ->
        {"ssh_host_ed25519_key", {:namedCurve, :ed25519}, [:"ssh-ed25519"]}

      true ->
        raise "No usable SSH host key found and none can be generated for the enabled algorithms: #{inspect(algs)}"
    end
  end

  defp attempt_host_key_write(daemon_opts, hkey_filename, key) do
    path = Path.join(daemon_opts[:system_dir], hkey_filename)

    with :ok <- File.mkdir_p(daemon_opts[:system_dir]),
         :ok <- File.write(path, encode_host_key(key)),
         :ok <- File.chmod(path, 0o600) do
      :ok
    else
      err ->
        Logger.warning("""
        [NervesSSH] Failed to write generated SSH host key to #{path} - #{inspect(err)}

        The SSH daemon will continue to run and use the generated key, but a new host key
        will be generated the next time the daemon is started.
        """)
    end
  end

  defp encode_host_key(
         ec_private_key(
           parameters: {:namedCurve, oid},
           publicKey: pub,
           privateKey: priv
         )
       )
       when oid in [{1, 3, 101, 112}, {1, 3, 101, 113}] do
    # OTP 24.3 (SSH 4.13.2) fixed OpenSSH encoding for the old :ed_pri tuple
    # (https://github.com/erlang/otp/pull/5520). Since OTP 25, the replacement
    # ECPrivateKey encoder omits the public-key suffix required by OpenSSH.

    alg_str = if oid == {1, 3, 101, 112}, do: "ssh-ed25519", else: "ssh-ed448"
    alg_l = byte_size(alg_str)
    pub_l = byte_size(pub)
    secret_l = byte_size(priv) + pub_l
    pubbuff = <<alg_l::32, alg_str::binary, pub_l::32, pub::binary>>
    pubbuff_l = byte_size(pubbuff)
    comment = "nerves_ssh-generated"
    comment_l = byte_size(comment)
    check = :crypto.strong_rand_bytes(4)

    encrypted =
      <<check::binary, check::binary, pubbuff::binary, secret_l::32, priv::binary, pub::binary,
        comment_l::32, comment::binary>>

    pad = for i <- 1..(8 - rem(byte_size(encrypted), 8)), into: <<>>, do: <<i>>
    encrypted_l = byte_size(encrypted <> pad)

    encoded =
      <<"openssh-key-v1", 0, 4::32, "none", 4::32, "none", 0::32, 1::32, pubbuff_l::32,
        pubbuff::binary, encrypted_l::32, encrypted::binary, pad::binary>>
      |> Base.encode64()
      |> String.codepoints()
      |> Enum.chunk_every(68)
      |> Enum.join("\n")

    """
    -----BEGIN OPENSSH PRIVATE KEY-----
    #{encoded}
    -----END OPENSSH PRIVATE KEY-----
    """
  end

  defp encode_host_key(key) do
    :public_key.pem_entry_encode(elem(key, 0), key)
    |> List.wrap()
    |> :public_key.pem_encode()
  end

  defp authorized_keys_path(opts) do
    user_dir = opts.daemon_option_overrides[:user_dir] || opts.user_dir
    Path.join(user_dir, "authorized_keys")
  end
end
