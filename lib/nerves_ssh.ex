# SPDX-FileCopyrightText: 2020 Frank Hunleth
# SPDX-FileCopyrightText: 2020 Jon Carstens
# SPDX-FileCopyrightText: 2022 Steffen Deusch
# SPDX-FileCopyrightText: 2025 Ben Youngblood
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule NervesSSH do
  @moduledoc File.read!("README.md")
             |> String.split("## Usage")
             |> Enum.fetch!(1)

  use GenServer

  alias NervesSSH.Options

  require Logger

  # In the very rare event that the Erlang ssh daemon crashes, give the system
  # some time to recover.
  @cool_off_time 500

  @default_name NervesSSH

  @dialyzer [{:no_opaque, handle_continue: 2}]

  @typedoc false
  @type state :: %__MODULE__{
          opts: Options.t(),
          sshd: pid() | nil,
          sshd_ref: reference() | nil
        }
  defstruct opts: [], sshd: nil, sshd_ref: nil

  @doc false
  @spec start_link(Options.t()) :: GenServer.on_start()
  def start_link(%Options{} = opts) do
    GenServer.start_link(__MODULE__, opts, name: opts.name)
  end

  @doc """
  Read the configuration options
  """
  @spec configuration(GenServer.name()) :: Options.t()
  def configuration(name \\ @default_name) do
    GenServer.call(name, :configuration)
  end

  @doc """
  Return information on the running ssh daemon.

  See [ssh.daemon_info/1](http://erlang.org/doc/man/ssh.html#daemon_info-1).
  """
  @spec info(GenServer.name()) :: {:ok, keyword()} | {:error, :bad_daemon_ref}
  def info(name \\ @default_name) do
    GenServer.call(name, :info)
  end

  @doc """
  Add an SSH public key to the authorized keys

  This also persists the key to `{USER_DIR}/authorized_keys` so that it can be
  used after restarting. Malformed lines and keys already supplied by
  configuration are not added to the file.

  Call `configuration/0` to inspect both key sources.

  Example:

  ```
  iex> NervesSSH.add_authorized_key("ssh-ed25519 AAAAC3NzaC...")
  ```
  """
  @spec add_authorized_key(GenServer.name(), String.t()) :: :ok
  def add_authorized_key(name \\ @default_name, key) when is_binary(key) do
    GenServer.call(name, {:add_authorized_key, key})
  end

  @doc """
  Remove a file-backed SSH public key

  This looks for an exact match. Call `configuration/0` to get the list of
  `:persisted_authorized_keys` entries to find those to remove. The
  `{USER_DIR}/authorized_keys` file is updated when a matching entry is removed.
  A key also supplied by configuration remains authorized.
  """
  @spec remove_authorized_key(GenServer.name(), String.t()) :: :ok
  def remove_authorized_key(name \\ @default_name, key) when is_binary(key) do
    GenServer.call(name, {:remove_authorized_key, key})
  end

  @doc """
  Add a user credential to the SSH daemon

  The password may be plaintext or a PBKDF2-SHA256 hash. Plaintext is hashed
  before it is stored.

  Empty and `nil` passwords are not supported.
  """
  @spec add_user(GenServer.name(), String.t(), nonempty_binary()) :: :ok
  def add_user(name \\ @default_name, user, password)
      when is_binary(password) and byte_size(password) > 0 do
    GenServer.call(name, {:add_user, [user, password]})
  end

  @doc """
  Remove a user credential from the SSH daemon
  """
  @spec remove_user(GenServer.name(), String.t()) :: :ok
  def remove_user(name \\ @default_name, user) do
    GenServer.call(name, {:remove_user, [user]})
  end

  @doc """
  Check a username and plaintext password

  This uses the same credentials as the built-in SSH password handler. No
  failed attempt tracking or rate-limiting is done.

  Returns `false` if the daemon is unavailable.
  """
  @spec valid_password?(GenServer.name(), String.t(), String.t()) :: boolean()
  def valid_password?(name \\ @default_name, user, password)
      when is_binary(user) and is_binary(password) do
    NervesSSH.UserPasswords.authorized?(name, user, password)
  end

  @doc """
  Add a subsystem to the SSH daemon

  If a subsystem with the same name already exists, it will be replaced.
  """
  @spec add_subsystem(GenServer.name(), :ssh.subsystem_spec()) :: :ok | {:error, term()}
  def add_subsystem(name \\ @default_name, subsystem_spec) do
    GenServer.call(name, {:add_subsystem, subsystem_spec})
  end

  @doc """
  Remove a subsystem from the SSH daemon
  """
  @spec remove_subsystem(GenServer.name(), charlist()) :: :ok | {:error, term()}
  def remove_subsystem(name \\ @default_name, subsystem_name) do
    GenServer.call(name, {:remove_subsystem, subsystem_name})
  end

  @impl GenServer
  def init(opts) do
    # Make sure we can attempt SSH daemon cleanup if
    # NervesSSH application gets shutdown
    Process.flag(:trap_exit, true)

    {:ok, %__MODULE__{opts: Options.normalize(opts)}, {:continue, :start_daemon}}
  end

  @impl GenServer
  def handle_continue(:start_daemon, state) do
    state = update_in(state.opts, &Options.load_authorized_keys/1)
    daemon_options = Options.daemon_options(state.opts)

    # Handle the case where we're restarted and terminate/2 wasn't called to
    # stop the ssh daemon. This should be very rare, but it happens since we
    # can't link to the ssh daemon and take it down when we go down (it already
    # has a link). This is harmless if the server isn't running.
    _ = :ssh.stop_daemon(:any, state.opts.port, :default)

    case :ssh.daemon(state.opts.port, daemon_options) do
      {:ok, sshd} ->
        {:noreply, %{state | sshd: sshd, sshd_ref: Process.monitor(sshd)}}

      error ->
        Logger.error("[NervesSSH] :ssd.daemon failed: #{inspect(error)}")
        Process.sleep(@cool_off_time)

        {:stop, {:ssh_daemon_error, error}, state}
    end
  end

  @impl GenServer
  def handle_call(:configuration, _from, state) do
    {:reply, state.opts, state}
  end

  def handle_call(:info, _from, state) do
    {:reply, :ssh.daemon_info(state.sshd), state}
  end

  def handle_call({fun, val}, _from, state) when fun in [:add_subsystem, :remove_subsystem] do
    new_state = update_in(state.opts, &apply(Options, fun, [&1, val]))
    daemon_options = Options.daemon_options(new_state.opts)

    case :ssh.daemon_replace_options(state.sshd, daemon_options) do
      {:ok, _} ->
        {:reply, :ok, new_state}

      {:error, reason} ->
        Logger.error("[NervesSSH] Failed to update daemon options: #{inspect(reason)}")
        # Keep old state if the update fails to avoid persisting bad options
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({fun, key}, _from, state)
      when fun in [:add_authorized_key, :remove_authorized_key] do
    opts = apply(Options, fun, [state.opts, key])

    if opts.persisted_authorized_keys != state.opts.persisted_authorized_keys do
      try_save_authorized_keys(opts)
    end

    {:reply, :ok, %{state | opts: opts}}
  end

  def handle_call({fun, args}, _from, state) when fun in [:add_user, :remove_user] do
    state = update_in(state.opts, &apply(Options, fun, [&1 | args]))

    {:reply, :ok, state}
  end

  @impl GenServer
  def handle_info({:DOWN, _ref, :process, _sshd, reason}, state) do
    Logger.warning(
      "[NervesSSH] sshd #{inspect(state.sshd)} crashed: #{inspect(reason)}. Restarting after delay."
    )

    Process.sleep(@cool_off_time)

    {:stop, {:ssh_crashed, reason}, state}
  end

  @impl GenServer
  def terminate(reason, state) do
    Logger.error("[NervesSSH] terminating with reason: #{inspect(reason)}")

    # NOTE: we can't link to the SSH daemon process, so we must manually stop
    # it if we terminate. terminate/2 is not guaranteed to be called, so it's
    # possible that this is not called.
    if state.sshd, do: :ssh.stop_daemon(state.sshd), else: :ok
  end

  defp try_save_authorized_keys(opts) do
    case Options.save_authorized_keys(opts) do
      :ok ->
        :ok

      error ->
        Logger.warning("[NervesSSH] Failed to save authorized_keys file: #{inspect(error)}")
    end
  end
end
