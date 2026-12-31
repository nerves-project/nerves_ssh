<!--
  SPDX-FileCopyrightText: 2020 Frank Hunleth
  SPDX-FileCopyrightText: 2020 Jon Carstens
  SPDX-FileCopyrightText: 2021 Jason Axelson
  SPDX-License-Identifier: CC-BY-4.0
-->

# NervesSSH

[![Hex version](https://img.shields.io/hexpm/v/nerves_ssh.svg "Hex version")](https://hex.pm/packages/nerves_ssh)
[![API docs](https://img.shields.io/hexpm/v/nerves_ssh.svg?label=hexdocs "API docs")](https://nerves-ssh.hexdocs.pm/NervesSSH.html)
[![Nerves compatibility](https://compatibility.nerves-project.org/badge/nerves_ssh.svg)](https://compatibility.nerves-project.org/packages/nerves_ssh)
[![CircleCI](https://dl.circleci.com/status-badge/img/gh/nerves-project/nerves_ssh/tree/main.svg?style=svg)](https://dl.circleci.com/status-badge/redirect/gh/nerves-project/nerves_ssh/tree/main)
[![REUSE status](https://api.reuse.software/badge/github.com/nerves-project/nerves_ssh)](https://api.reuse.software/info/github.com/nerves-project/nerves_ssh)

Manage an SSH daemon and its subsystems on Nerves devices. It has the following
features:

1. Automatic startup of the SSH daemon on initialization
1. Ability to hook the SSH daemon into a supervision tree of your choosing
1. Easy setup of SSH firmware updates for Nerves
1. Easy shell and exec setup for Erlang, Elixir, and LFE
1. Some protection from easy-to-make mistakes that would cause ssh to not be
   available

## Usage

This library wraps Erlang/OTP's [SSH
daemon](http://erlang.org/doc/man/ssh.html#daemon-1) to make it easier to use
reliably with Nerves devices.

Most importantly, it makes it possible to segment failures in other OTP
applications from terminating the daemon and it recovers from rare scenarios
where the daemon terminates without automatically restarting.

It can be started automatically as an OTP application or hooked into a
supervision tree of your creation. Most Nerves users start it automatically as
an OTP application. This is easy, but may be limiting and it requires that you
use the application environment. See the following sections for options:

### Starting as an OTP application

If you're using [`:nerves_pack`](https://hex.pm/packages/nerves_pack) v0.4.0 or
later, you don't need to do anything except verify the `:nerves_ssh`
configuration in your `config.exs` (see below). If you are not using
`:nerves_pack`, add `:nerves_ssh` to your `mix` dependency list:

```elixir
def deps do
  [
    {:nerves_ssh, "~> 0.1.0", targets: @all_targets}
  ]
end
```

And then include it in `:shoehorn`'s `:init` list:

```elixir
config :shoehorn,
  init: [:nerves_runtime, :vintage_net, :nerves_ssh]
```

`:nerves_ssh` will work if you do not add it to the `:init` list. However, if
your main OTP application stops, OTP may stop `:nerves_ssh`, and that would make
your device inaccessible via SSH.

### Igniter

If your project uses [Igniter](https://hex.pm/packages/igniter), the dependency
and the configuration can be added with:

```sh
mix igniter.install nerves_ssh
```

This sets up public key authentication like `mix nerves.new` does: the `config
:nerves_ssh` that it adds to `config/target.exs` reads the public keys in
`~/.ssh/id_{rsa,ecdsa,ed25519}.pub` when the firmware is built. No key material
is written to your project. If the project has a list of applications to start
early (`config :nerves, application_sort: [init: [...]]` or `config :shoehorn,
init: [...]`), `:nerves_ssh` is added to it. Existing `:nerves_ssh`
configuration is left alone. Pass `--ssh-username NAME` to set up username and
password login instead of public keys (see below). See
[Configuration](#configuration) for what else can be set.

#### Username and password login

Public key authentication is what you want in most cases. If you need to log in
with a username and password as well, there's an opt-in task for a project that
already has `:nerves_ssh`:

```sh
mix nerves_ssh.add_user --ssh-username admin
```

This prompts for a password and adds the user with a salted hash of it to
`:user_passwords` in your `config :nerves_ssh`. Pass `--ssh-password` to skip
the prompt, which leaves the password in your shell history. See the
Authentication section below.

### Starting as part of one of your supervision trees

If you want to do this, make sure that you do NOT specify `:nerves_ssh` in your
`config.exs`. The `:nerves_ssh` key decides whether or not to automatically
launch based on this.

Then when specifying the children for your supervisor, add `NervesSSH` like
this:

```elixir
    {NervesSSH, nerves_ssh_options}
```

The `nerves_ssh_options` should be a `NervesSSH.Options` struct. See the
`Configuration` section option fields that you may specify. Calling
`NervesSSH.Options.with_defaults(my_options_list)` to build the
`nerves_ssh_options` value is one way of getting reasonable defaults.

## Configuration

NervesSSH supports the following configuration items:

- `:authorized_keys` - a list of SSH authorized keys that are not persisted
- `:user_passwords` - a list of `{username, PBKDF2-SHA256 hash}` tuples
- `:unlisted_user_password` - a PBKDF2-SHA256 hash for usernames not in `:user_passwords`
- `:port` - the TCP port to use for the SSH daemon. Defaults to `22`.
- `:subsystems` - a list of [SSH subsystems
  specs](https://erlang.org/doc/man/ssh.html#type-subsystem_spec) to start.
  Defaults to SFTP and `ssh_subsystem_fwup`
- `:system_dir` - where to find host keys. Defaults to `"/data/nerves_ssh"`
- `:shell` - the language of the shell (`:elixir`, `:erlang`, `:lfe`, or
  `:disabled`). Defaults to `:elixir`.
- `:exec` - the language to use for commands sent over ssh (`:elixir`, `:erlang`,
  `lfe`, or `:disabled`). Defaults to `:elixir`.
- `:iex_opts` - additional options to use when starting up IEx
- `:daemon_option_overrides` - additional options to pass to `:ssh.daemon/2`.
  These take precedence and are unchecked. Be careful using this since it can
  break other options. MFAs may be used instead of function refs for OTP 28+.

### SSH host keys

SSH identifies itself to clients using a host key. Clients can record the key
and use it to detect man-in-the-middle attacks and other shenanigans on future
connections. Host keys are stored in the `:system_dir` (see configuration) and
named `ssh_host_ecdsa_key`, `ssh_host_rsa_key`, `ssh_host_ed25519_key`, etc.

NervesSSH will create a host key the first time it starts if one does not exist.
The key will be stored in `:system_dir`. Be aware that the host key is not
encrypted or protected so anyone with access to the device can get it if they
choose.

If the `:system_dir` is not writable, NervesSSH will create an in-memory host
key so that users can still log in. In fact, even if the file system is
writable, NervesSSH will verify the host key before using it and recreate it if
corrupt. The goal is that broken host keys to not result in a situation where
it's impossible to log into a device. Your SSH client complaining about the host
key changing will be the hint that something is wrong.

NervesSSH reuses existing usable host keys. When it needs to generate one, it
tries ECDSA P-521, ECDSA P-384, 2048-bit RSA, Ed448, ECDSA P-256, and Ed25519,
in that order, skipping algorithms that are unavailable or disabled.

If you rewrite your MicroSD cards often and don't want to get SSH client errors,
add the following to your `~/.ssh/config`:

```sshconfig
Host nerves.local
    UserKnownHostsFile /dev/null
    StrictHostKeyChecking no
```

### SSH hardening

The Erlang SSH daemon supports various
[hardening](https://www.erlang.org/doc/apps/ssh/hardening.html) options.
NervesSSH sets these with defaults more appropriate for embedded devices. You
can override these settings with `:daemon_option_overrides`.

| Option                   | Erlang default                                  | NervesSSH setting | Reason                                                                                                   |
| ------------------------ | ----------------------------------------------- | ----------------- | -------------------------------------------------------------------------------------------------------- |
| `:parallel_login`        | `false`                                         | `true`            | Prevents one stalled login from holding up other clients                                                 |
| `:max_sessions`          | `1024` or `:infinity`, depending on OTP release | `16`              | Bounds resource use on embedded devices, including for unauthenticated connections                       |
| `:max_channels`          | `256` or `:infinity`, depending on OTP release  | `8`               | Limits how many shells, commands, or subsystems a single connection can run at once                      |
| `:hello_timeout`         | `30_000` ms                                     | `10_000` ms       | Frees the connection slot sooner if the client doesn't send an SSH greeting                              |
| `:negotiation_timeout`   | `120_000` ms                                    | `60_000` ms       | Frees slots sooner when key exchange or authentication stalls, while allowing time for interactive login |
| `:max_initial_idle_time` | `:infinity`                                     | `60_000` ms       | Reclaims connections that authenticate but never open a channel                                          |
| `:idle_time`             | `:infinity`                                     | `300_000` ms      | Reclaims connections five minutes after the last channel closes, leaving time for connection reuse       |
| `:id_string`             | `Erlang/<SSH application version>`              | `:random`         | Avoids advertising the Erlang SSH version in the banner                                                  |
| `:modify_algorithms`     | No modifications                                | See below         | Prevents negotiation of legacy ciphers and selected key exchange and MAC algorithms                      |

The `:modify_algorithms` setting removes legacy algorithms from the OTP
defaults.

The channel-idle timeouts do not limit how long an open shell, SFTP session, or
firmware update can run.

The built-in [SFTP
subsystem](https://www.erlang.org/doc/apps/ssh/ssh_sftpd.html) also has
hardening options:

| Option         | Erlang default  | NervesSSH setting | Reason                                                                  |
| -------------- | --------------- | ----------------- | ----------------------------------------------------------------------- |
| `:max_handles` | `1000`          | `64`              | Limits open file and directory handles per SFTP channel                 |
| `:max_files`   | `0` (unlimited) | `64`              | Returns directory entries in batches without limiting the total listing |

These are subsystem options. To override them, supply an SFTP spec built with
`:ssh_sftpd.subsystem_spec/1` in `:subsystems`. The default SFTP subsystem still
starts in `/` and does not change filesystem access restrictions.

See [ssh-audit](https://github.com/jtesta/ssh-audit) for one third-party tool
for checking your SSH configuration.

## Authentication

It's possible to set up a number of authentication strategies with the Erlang
SSH daemon. Currently, only simple public key and username/password
authentication setups are supported by `:nerves_ssh`. Both of them work fine for
getting started. As needs become more sophisticated, you can pass options to
`:daemon_option_overrides`.

### Public key authentication

Public ssh keys can be specified so that matching clients can connect. These
come from files like your `~/.ssh/id_rsa.pub` or `~/.ssh/id_ecdsa.pub` that were
created when you created your `ssh` keys. If you haven't done this, the
following
[article](https://help.github.com/articles/generating-a-new-ssh-key-and-adding-it-to-the-ssh-agent/)
may be helpful. Here's an example that uses the application config:

```elixir
config :nerves_ssh,
  authorized_keys: [
    "ssh-rsa
AAAAB3NzaC1yc2EAAAADAQABAAAAgQDBCdMwNo0xOE86il0DB2Tq4RCv07XvnV7W1uQBlOOE0ZZVjxmTIOiu8XcSLy0mHj11qX5pQH3Th6Jmyqdj",
    "ssh-rsa
AAAAB3NzaC1yc2EAAAADAQABAAACAQCaf37TM8GfNKcoDjoewa6021zln4GvmOiXqW6SRpF61uNWZXurPte1u8frrJX1P/hGxCL7YN3cV6eZqRiF"
  ]
```

Here's another way that may work well for you that avoids needing to commit your
keys:

```elixir
config :nerves_ssh,
  authorized_keys: [
    File.read!(Path.join(System.user_home!, ".ssh/id_rsa.pub"))
  ]
```

Configured keys and keys in `{USER_DIR}/authorized_keys` both grant access.
Configured keys are never copied to that file. Use
`NervesSSH.add_authorized_key/1` and `NervesSSH.remove_authorized_key/1` to
manage file-backed keys at runtime. Existing file entries, including keys copied
there by earlier releases, remain authorized until removed from the file.

### Username/password authentication

The SSH console uses public key authentication by default, but it can be
configured for usernames and passwords via the `:user_passwords` key. Both
`user_passwords` and `unlisted_user_password` require PBKDF2-SHA256 hashes.
Plaintext credentials in these options cannot authenticate:

```elixir
config :nerves_ssh,
  user_passwords: [
    {"username", "pbkdf2_sha256$600000$00112233445566778899aabbccddeeff$gcP7MT74Z6xJ77jXqUSRPmhFhtWn6po5cEnG/ri+VGU="}
  ]
```

The example hash above is for the word `password`.

Since Nerves devices may only have one user, it's convenient to ignore the
username altogether. The `unlisted_user_password` option supports this use case.
Normally `user_passwords` isn't used for this case, but if it is, then the
passwords in it take precedence. Here's an example:

```elixir
config :nerves_ssh,
  unlisted_user_password: "pbkdf2_sha256$600000$00112233445566778899aabbccddeeff$gcP7MT74Z6xJ77jXqUSRPmhFhtWn6po5cEnG/ri+VGU="
```

To generate passwords interactively, run `mix nerves_ssh.gen_password`. If you
find that password checks are slow on the device, you can increase the PBKDF2
iteration count using the `--iterations` option. The default is 600,000 and can
be customized globally with `config :nerves_ssh, pbkdf2_iterations: 800_000`.

In Elixir, you can also call `NervesSSH.PBKDF2.hash/1` and use a non-default
number of iterations with `NervesSSH.PBKDF2.hash/2`.

Passwords are limited to 1,024 bytes, and hashes may use 1,000 to 2,000,000
iterations (600,000 by default). Invalid or excessively costly hashes cannot
authenticate.

Use `NervesSSH.add_user/3` and `NervesSSH.remove_user/2` to manage credentials
at runtime. Unlike configuration options, `add_user/3` accepts both plaintext
passwords and PBKDF2-SHA256 hashes. Runtime credentials are not saved to disk
and are lost when `NervesSSH` restarts.

## Troubleshooting

### subsystem request failed on channel 0

Erlang/OTP 29.0.6 has an update that causes programs that use the ssh subsystem
feature to fail. This includes `sftp` and Nerves OTA updates via `ssh`. The `mix
upload` task works around this issue internally. For everything else, the
workaround is to unset the environment before making the connection. For
example:

```sh
env -i sftp nerves.local
```
