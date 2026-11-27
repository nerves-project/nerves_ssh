# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.NervesSsh.AddUser.Docs do
  @moduledoc false

  @spec short_doc() :: String.t()
  def short_doc() do
    "Sets up username and password login for nerves_ssh."
  end

  @spec example() :: String.t()
  def example() do
    "mix nerves_ssh.add_user --ssh-username admin"
  end

  @spec long_doc() :: String.t()
  def long_doc() do
    """
    #{short_doc()}

    Prompts for a password and adds the user with a salted hash of it to
    `:user_passwords` in the project's `config :nerves_ssh`. If the user is
    already there, its password is replaced.

    The configuration is added to the existing `config :nerves_ssh` in
    `config/target.exs` or `config/config.exs` when there is one. Otherwise it
    is added to `config/target.exs` when that file exists (a Nerves project)
    and to `config/config.exs` if not.

    ## Example

    ```bash
    #{example()}
    ```

    ## Options

    * `--ssh-username` - The name to log in with. Required.
    * `--ssh-password` - The password. You're prompted for it if it isn't
      passed. Passing it leaves the password in your shell history.
    """
  end
end

if Code.ensure_loaded?(Igniter) do
  defmodule Mix.Tasks.NervesSsh.AddUser do
    @shortdoc "#{__MODULE__.Docs.short_doc()}"

    @moduledoc __MODULE__.Docs.long_doc()

    use Igniter.Mix.Task

    alias Igniter.Code.List
    alias Igniter.Project.Config
    alias Sourceror.Zipper

    @impl Igniter.Mix.Task
    def info(_argv, _composing_task) do
      %Igniter.Mix.Task.Info{
        group: :nerves_ssh,
        example: __MODULE__.Docs.example(),
        schema: [ssh_username: :string, ssh_password: :string]
      }
    end

    @impl Igniter.Mix.Task
    def igniter(igniter) do
      username = igniter.args.options[:ssh_username]

      cond do
        is_nil(username) ->
          Igniter.add_issue(igniter, "Pass the user to add with --ssh-username.")

        not (username =~ ~r/\A[[:graph:]]+\z/u) ->
          Igniter.add_issue(
            igniter,
            "Invalid --ssh-username #{inspect(username)}. Expected printable characters without whitespace."
          )

        true ->
          password = igniter.args.options[:ssh_password] || prompt()

          if byte_size(password) in 1..1024 do
            add_user(igniter, username, password)
          else
            Igniter.add_issue(igniter, "The password must be between 1 and 1024 bytes.")
          end
      end
    end

    # Same input handling as `mix nerves_ssh.gen_password`
    defp prompt() do
      case Mix.shell().prompt("SSH password:") do
        :eof -> ""
        input -> String.trim_trailing(input)
      end
    end

    defp add_user(igniter, username, password) do
      file = config_file(igniter)
      path = Path.join("config", file)
      before = content(igniter, path)

      if current?(before, username, password) do
        igniter
      else
        hash = NervesSSH.PBKDF2.hash(password)
        user = Sourceror.parse_string!("{#{inspect(username)}, #{inspect(hash)}}")

        igniter =
          Config.configure(igniter, file, :nerves_ssh, [:user_passwords], {:code, [user]},
            updater: &put_user(&1, username, user)
          )

        if content(igniter, path) == before do
          Igniter.add_issue(
            igniter,
            "Couldn't add #{inspect(username)}: :user_passwords in #{path} isn't a list."
          )
        else
          Igniter.add_notice(igniter, """
          nerves_ssh: #{path} now lets #{inspect(username)} log in over SSH
          with the password. It's stored as a salted PBKDF2 hash.
          """)
        end
      end
    end

    defp content(igniter, path) do
      if Igniter.exists?(igniter, path) do
        igniter = Igniter.include_existing_file(igniter, path)
        igniter.rewrite |> Rewrite.source!(path) |> Rewrite.Source.get(:content)
      end
    end

    # Hashes are salted, so the user's existing one is checked to keep a
    # second run from changing the file.
    defp current?(nil, _username, _password), do: false

    defp current?(content, username, password) do
      user = Regex.escape(inspect(username))

      case Regex.run(~r/{#{user},\s*"(pbkdf2_sha256\$[^"]+)"}/, content) do
        [_, hash] -> NervesSSH.PBKDF2.verify?(hash, password)
        nil -> false
      end
    end

    # Prefer the file that has the project's `config :nerves_ssh`
    defp config_file(igniter) do
      default =
        if Igniter.exists?(igniter, "config/target.exs"), do: "target.exs", else: "config.exs"

      Enum.find(["target.exs", "config.exs"], default, fn file ->
        Igniter.exists?(igniter, Path.join("config", file)) and
          Config.configures_root_key?(igniter, file, :nerves_ssh)
      end)
    end

    defp put_user(zipper, username, user) do
      with true <- List.list?(zipper),
           {:ok, zipper} <- List.remove_from_list(zipper, &user?(&1, username)) do
        List.append_to_list(zipper, user)
      else
        _ -> {:error, "not a list"}
      end
    end

    defp user?(%Zipper{node: {:__block__, _, [{name, _hash}]}}, username),
      do: unwrap(name) == username

    defp user?(_zipper, _username), do: false

    defp unwrap({:__block__, _, [value]}), do: value
    defp unwrap(value), do: value
  end
else
  defmodule Mix.Tasks.NervesSsh.AddUser do
    @shortdoc "#{__MODULE__.Docs.short_doc()} | Install `igniter` to use"

    @moduledoc __MODULE__.Docs.long_doc()

    use Mix.Task

    @impl Mix.Task
    def run(_argv) do
      Mix.shell().error("""
      The task 'nerves_ssh.add_user' requires igniter. Please install igniter and try again.

      For more information, see: https://igniter.hexdocs.pm/readme.html#installation
      """)

      exit({:shutdown, 1})
    end
  end
end
