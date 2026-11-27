# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.NervesSsh.Install.Docs do
  @moduledoc false

  @spec short_doc() :: String.t()
  def short_doc() do
    "Installs nerves_ssh in your Nerves project."
  end

  @spec example() :: String.t()
  def example() do
    "mix igniter.install nerves_ssh"
  end

  @spec long_doc() :: String.t()
  def long_doc() do
    """
    #{short_doc()}

    Configures public key authentication the same way `mix nerves.new` does:
    the public SSH keys found in `~/.ssh` on the build machine are read when
    the firmware is built and become the device's `:authorized_keys`. No key
    material is written to your project.

    The configuration is added to `config/target.exs`. Nothing is changed if
    `:nerves_ssh` is already configured or that file doesn't exist.

    If the project has a list of applications to start early
    (`config :nerves, application_sort: [init: [...]]` or
    `config :shoehorn, init: [...]`), `:nerves_ssh` is added to it so that the
    device stays reachable over SSH if your application fails to start.

    ## Example

    ```bash
    #{example()}
    ```

    ## Options

    * `--ssh-username` - Set up username and password login for this user
      instead of public key authentication. This runs `mix nerves_ssh.add_user`,
      which prompts for the password.
    * `--ssh-password` - The password. Only used with `--ssh-username`.
      Passing it leaves the password in your shell history.

    See the `nerves_ssh` README for the other settings (`:port`, `:shell`,
    etc.) that can be added to the generated `config :nerves_ssh` afterwards.
    """
  end
end

if Code.ensure_loaded?(Igniter) do
  defmodule Mix.Tasks.NervesSsh.Install do
    @shortdoc "#{__MODULE__.Docs.short_doc()}"

    @moduledoc __MODULE__.Docs.long_doc()

    use Igniter.Mix.Task

    alias Igniter.Code.Common
    alias Igniter.Project.Config
    alias Sourceror.Zipper

    @target_config "config/target.exs"

    # Any of these configuring :nerves_ssh means that the user already set it up
    @checked_configs [
      "config/config.exs",
      "config/target.exs",
      "config/runtime.exs",
      "config/host.exs",
      "config/dev.exs",
      "config/prod.exs"
    ]

    # Lists of applications to start early: Nerves 2 and shoehorn (Nerves 1.x)
    @init_lists [{:nerves, [:application_sort, :init]}, {:shoehorn, [:init]}]

    @impl Igniter.Mix.Task
    def info(_argv, _composing_task) do
      %Igniter.Mix.Task.Info{
        group: :nerves_ssh,
        example: __MODULE__.Docs.example(),
        # `--ssh-username` and `--ssh-password` belong to
        # nerves_ssh.add_user. Listing it here makes them available.
        schema: [],
        defaults: [],
        aliases: [],
        composes: ["nerves_ssh.add_user"]
      }
    end

    @impl Igniter.Mix.Task
    def igniter(igniter) do
      options = igniter.args.options

      cond do
        options[:ssh_username] ->
          igniter |> Igniter.compose_task("nerves_ssh.add_user") |> start_early()

        options[:ssh_password] ->
          Igniter.add_issue(igniter, "--ssh-password needs --ssh-username.")

        true ->
          igniter |> configure_authorized_keys() |> start_early()
      end
    end

    defp configure_authorized_keys(igniter) do
      cond do
        already_configured?(igniter) ->
          igniter

        Igniter.exists?(igniter, @target_config) ->
          igniter
          |> Igniter.update_file(@target_config, &add_authorized_keys(&1, @target_config))
          |> Igniter.add_notice(notice())

        true ->
          Igniter.add_notice(igniter, """
          nerves_ssh: no #{@target_config} was found, so nothing was configured.
          See the nerves_ssh README for what to add to your device's configuration.
          """)
      end
    end

    # The README recommends starting `:nerves_ssh` early so that the device
    # stays reachable when the main application fails to start. This only
    # extends a list that the project already has (Nerves 2's
    # `:application_sort` or shoehorn's `:init`). `:nerves_pack` in the list
    # already covers `:nerves_ssh` since it depends on it.
    defp start_early(igniter) do
      Enum.reduce(@init_lists, igniter, fn {app, key_path}, igniter ->
        case init_list_file(igniter, app, key_path) do
          nil ->
            igniter

          file ->
            Config.configure(igniter, file, app, key_path, [:nerves_ssh],
              updater: &append_to_init_list/1
            )
        end
      end)
    end

    defp init_list_file(igniter, app, key_path) do
      Enum.find(["target.exs", "config.exs"], fn file ->
        Igniter.exists?(igniter, Path.join("config", file)) and
          Config.configures_key?(igniter, file, app, key_path)
      end)
    end

    # Anything other than a literal list is left alone
    defp append_to_init_list(zipper) do
      case Common.within(zipper, &append_nerves_ssh/1) do
        {:ok, zipper} -> {:ok, zipper}
        :error -> {:ok, zipper}
      end
    end

    defp append_nerves_ssh(list) do
      cond do
        not Igniter.Code.List.list?(list) -> :error
        in_list?(list, :nerves_pack) or in_list?(list, :nerves_ssh) -> :error
        true -> Igniter.Code.List.append_to_list(list, :nerves_ssh)
      end
    end

    defp in_list?(list, app) do
      Igniter.Code.List.find_list_item_index(list, &Common.nodes_equal?(&1, app)) != nil
    end

    defp already_configured?(igniter) do
      Enum.any?(@checked_configs, fn path ->
        Igniter.exists?(igniter, path) and configures_nerves_ssh?(igniter, path)
      end)
    end

    defp configures_nerves_ssh?(igniter, path) do
      igniter = Igniter.include_existing_file(igniter, path)

      case Rewrite.source(igniter.rewrite, path) do
        {:ok, source} ->
          source
          |> Rewrite.Source.get(:quoted)
          |> Zipper.zip()
          |> Zipper.find(&nerves_ssh_config?/1)
          |> is_struct()

        _ ->
          false
      end
    end

    # Matches `config :nerves_ssh, ...` at any depth so that config in an
    # `if`/`case` block counts as well.
    defp nerves_ssh_config?({:config, _, [app | _]}), do: unwrap(app) == :nerves_ssh
    defp nerves_ssh_config?(_), do: false

    defp unwrap({:__block__, _, [value]}), do: value
    defp unwrap(value), do: value

    # The block is spliced into the file as text instead of going through the
    # AST so that it comes out exactly like `mix nerves.new` writes it (blank
    # lines and comments included) and the rest of the file stays as it was.
    defp add_authorized_keys(source, path) do
      quoted = Rewrite.Source.get(source, :quoted)
      lines = source |> Rewrite.Source.get(:content) |> String.split("\n")
      code = config_code(keys_variable(quoted), path)

      # `import_config` has to stay last so that what it imports can override
      index = import_config_index(quoted) || trailing_import_comment_index(lines) || length(lines)
      {before, rest} = Enum.split(lines, index)

      content =
        [trim_blank_lines(before), String.trim_trailing(code), trim_blank_lines(rest)]
        |> Enum.reject(&(&1 == ""))
        |> Enum.join("\n\n")

      Rewrite.Source.update(source, :content, content <> "\n")
    end

    # 0-based index of the line where the first top-level `import_config`
    # starts. Comments right above it belong to it.
    defp import_config_index(quoted) do
      Enum.find_value(top_level(quoted), fn
        {:import_config, meta, [_]} ->
          comment_lines = for %{line: line} <- meta[:leading_comments] || [], do: line
          Enum.min([meta[:line] | comment_lines]) - 1

        _ ->
          nil
      end)
    end

    defp top_level({:__block__, _, statements}), do: statements
    defp top_level(statement), do: [statement]

    # `mix nerves.new` ends config/target.exs with a commented out
    # `import_config`. Stay above that too so that uncommenting it works.
    defp trailing_import_comment_index(lines) do
      trailing = lines |> Enum.reverse() |> Enum.take_while(&(&1 =~ ~r/^\s*(#.*)?$/))

      if Enum.any?(trailing, &(&1 =~ "import_config")) do
        length(lines) - length(trailing)
      end
    end

    defp trim_blank_lines(lines), do: lines |> Enum.join("\n") |> String.trim()

    # The template uses `keys`. Only pick something else when that name is
    # already taken in the file so that an existing variable isn't clobbered.
    defp keys_variable(quoted) do
      {_, used?} =
        Macro.prewalk(quoted, false, fn
          {:keys, _, ctx} = node, _ when is_atom(ctx) -> {node, true}
          node, acc -> {node, acc}
        end)

      if used?, do: "nerves_ssh_keys", else: "keys"
    end

    defp config_code(var, path) do
      """
      # Configure the device for SSH IEx prompt access and firmware updates
      #
      # * See https://nerves-ssh.hexdocs.pm/readme.html for general SSH configuration
      # * See https://ssh-subsystem-fwup.hexdocs.pm/readme.html for firmware updates

      #{var} =
        System.user_home!()
        |> Path.join(".ssh/id_{rsa,ecdsa,ed25519}.pub")
        |> Path.wildcard()

      if #{var} == [],
        do:
          Mix.raise(\"""
          No SSH public keys found in ~/.ssh. An ssh authorized key is needed to
          log into the Nerves device and update firmware on it using ssh.
          See your project's #{path} for this error message.
          \""")

      config :nerves_ssh,
        authorized_keys: Enum.map(#{var}, &File.read!/1)
      """
    end

    defp notice() do
      """
      nerves_ssh: #{@target_config} now reads your public SSH keys from
      ~/.ssh/id_{rsa,ecdsa,ed25519}.pub when the firmware is built and
      authorizes them to log into the device. The build fails if none exist.
      Create one with `ssh-keygen -t ed25519` or edit the configuration to
      point at the keys you want. No keys were copied into the project.
      """
    end
  end
else
  defmodule Mix.Tasks.NervesSsh.Install do
    @shortdoc "#{__MODULE__.Docs.short_doc()} | Install `igniter` to use"

    @moduledoc __MODULE__.Docs.long_doc()

    use Mix.Task

    @impl Mix.Task
    def run(_argv) do
      Mix.shell().error("""
      The task 'nerves_ssh.install' requires igniter. Please install igniter and try again.

      For more information, see: https://igniter.hexdocs.pm/readme.html#installation
      """)

      exit({:shutdown, 1})
    end
  end
end
