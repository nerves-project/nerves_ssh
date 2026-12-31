<!--
  SPDX-FileCopyrightText: None
  SPDX-License-Identifier: CC0-1.0
-->

# Changelog

## v2.1.0

This release prefers creating ECDSA P-521, ECDSA P-384, and RSA host keys over
Ed25519 (previous preference) and P-256 keys. Host keys are only created if
missing so upgrades won't see a change.

### Updates

* Support ECDSA P-521, ECDSA P-384, and Ed448 host keys. Previously these were
  ignored.

## v2.0.0

This release has a number of security-related changes to improve the default
configuration. It has breaking changes so see the upgrading section.

### Upgrading

* Configured SSH keys are no longer copied to `authorized_keys`. Runtime key
  removal affects only file-backed keys, now listed separately in
  `configuration/0` as `persisted_authorized_keys`. Remove any old copies
  from disk when revoking or rotating configured keys.
* Passwords in application configuration must be PBKDF2-SHA256 hashes.
  Replace plaintext entries with hashes from `mix nerves_ssh.gen_password`.
  `NervesSSH.add_user/3` still accepts plaintext at runtime.

### Updates

* Add an Igniter installer and `mix nerves_ssh.add_user` for project setup.
  These are only present when using Igniter. Nerves 2 strips the mix tasks from
  release firmware.
* Add `:unlisted_user_password`, configurable PBKDF2 iterations, and APIs for
  checking credentials outside SSH and parsing password hashes.
* Enable parallel SSH logins so a stalled handshake doesn't block other
  clients. Tighten SSH timeouts and resource limits, and cap SFTP handles
  and directory response sizes. See `README.md` for new defaults and reasoning.

### Fixes

* Skip malformed or unsupported authorized keys without dropping valid keys.
* Use newly generated Ed25519 host keys on first startup, even when they
  cannot be saved, and preserve the original error if startup fails. This fixes
  an unneeded crash/restart.

## v1.4.0

This release removes support for empty password logins (not public key, but user
and the hitting enter key for the password), and uses PBKDF2 password hashes in
the configuration. If you are using username/password authentication, it is
highly recommended that you update your configuration even if you don't care
about password security. Passwords get hashed on init so keeping cleartext
passwords will slow bootup.

Run the following to generate the hashes that replace the cleartext ones in your
application config:

```
mix nerves_ssh.gen_password
```

* Updates
  * Remove support for empty password users
  * Only use PBKDF2 hashed passwords. Clear-text passwords are converted on
    initialization
  * Require Elixir 1.17 and later

## v1.3.3

* Fixes
  * Work around the current OTP behavior when checking password options which
    is to run crypto:pbkdf2_hmac/5 with 600,000 iterations of HMAC-SHA256.
    See https://github.com/erlang/otp/pull/11907 for the currently pending fix
    PR. The change here is trivial so there's no reason to wait for a new OTP
    release.

## v1.3.2

* Fixes
  * Use constant time password comparison when checking passwords

## v1.3.1

* Updates
  * Support OTP 29's change to require explicitly enabling exec support for
    Erlang. Nearly all Nerves users either disable exec or use Elixir to evaluate
    execs, so this probably doesn't affect many people.

## v1.3.0

This release completely removes support for the SCP protocol. This shouldn't
affect use of the `scp` commandline program since it was updated to use the SFTP
protocol in 2022. See https://www.openssh.org/txt/release-9.0.

The code is being removed to avoid needing to maintain or audit it for security
issues.

## v1.2.0

* Updates
  * Support specifying MFAs instead of function refs for the
    `:daemon_option_overrides` option. This is sometimes needed with OTP 28 to
    avoid an application environment checks.

## v1.1.0

This release removes support for Elixir 1.13.

* Updates
  * Add `NervesSSH.add_subsystem/2` and `NervesSSH.remove_system/2` for
    managing subsystems at runtime. @bjyoungblood
  * Clarify licensing and copyrights to become [REUSE](https://reuse.software/)
    compliant
  * Minor updates to fix Elixir 1.19 warnings

## v1.0.1

This release adds support for Elixir 1.18.

* Fixes
  * Automatically specify or adjust IEx's `:dot_iex` option depending on the
    Elixir version. No changes to user code is needed, but once you upgrade to
    Elixir 1.18, if you're specifying a custom `:dot_iex_path` (unlikely), you
    should update it.

## v1.0.0

This release adds support for Elixir 1.17 and removes support for Elixir 1.12
and earlier. It has no other functional differences with v0.4.3.

## v0.4.3

This release is almost entirely code cleanup and improved documentation.
The only notable change is you now must use atoms or module names for the
`:name` option with daemon processes.

* Updated
  * Remove registry and rely on GenServer name registration
  * Excluded unused `:user_passwords` key when `:pwdfun` is used

## v0.4.2

* Fixed
  * Fix all compiler warnings and deprecations with Elixir 1.15

## v0.4.1

* Fixed
  * Default `SSHSubsystemFwup` config would overwrite any user defined config
    preventing FWUP handling customization (thanks @ConnorRigby!)

## v0.4.0

* New features
  * `NervesSSH.Options` now supports a `:name` key to use when starting the
    SSH daemon. This allows a user to run multiple SSH daemons on the same
    device without name conflicts (thanks @SteffenDE)

* Fixed
  * The SSH daemon could fail to start if the system/user directories were bad
    or if the file system was not ready/mounted to support writing to disk. In
    those cases, NervesSSH now attempts to write to tmpfs at
    `/tmp/nerves_ssh/<original path>` to help prevent the daemon from crashing

## v0.3.0

`NervesSSH` now requires Elixir >= 1.10 and OTP >=23

* New features
  * Support for adding authorized public keys at runtime
  * Authorized public keys are also saved/read from `authorized_keys` file
  * Support for adding user credentials at runtime
  * Server host key is now generated on device if missing rather than
    relying on hard-coded host key provided by this lib. This should not
    be a breaking change, though you may be prompted to trust the new
    host key if `StrictHostKeyChecking yes` is set in your `~/.ssh/config`

## v0.2.3

* New features
  * Initial support for using `scp` to copy files. Not all `scp` features work,
    but uploading and downloading individual files does. Thanks to Connor Rigby
    and Binary Noggin for this feature.

## v0.2.2

* Improvements
  * Fix a deprecation warning on OTP 24.0.1 and later
  * Add support for LFE shells. LFE must be a dependency of your project for
    this to work.

## v0.2.1

* Improvements
  * Raise an error at compile-time if the application environment looks like
    it's using the `:nerves_firmware_ssh` key instead of the `:nerves_ssh` one.

## v0.2.0

This update makes using the application environment optional. If you don't have
any settings for `:nerves_ssh` in your `config.exs`, `:nerves_ssh` won't start.
You can then add `{NervesSSH, your_options}` to the supervision tree of your
choice.

## v0.1.0

Initial release
