# SPDX-FileCopyrightText: None
#
# SPDX-License-Identifier: CC0-1.0
#
# Start an SSH daemon on port 2222
#
# Run:
#     mix run examples/subsystem_sh.exs
#
# Then from another terminal:
#     ssh -p 2222 -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no localhost
#
# Password: password

tmp_dir = Path.join(System.tmp_dir!(), "nerves_ssh_demo")
user_dir = Path.join(tmp_dir, "user")
system_dir = Path.join(tmp_dir, "system")

File.mkdir_p!(user_dir)
File.mkdir_p!(system_dir)

{:ok, _pid} =
  NervesSSH.Options.with_defaults(
    name: :subsystem_sh_demo,
    port: 2222,
    unlisted_user_password: NervesSSH.PBKDF2.hash("password"),
    system_dir: system_dir,
    user_dir: user_dir
  )
  |> NervesSSH.start_link()

IO.puts("""
SSH daemon running on port 2222

User dir: #{user_dir}
System dir: #{system_dir}

Connect with:

ssh -p 2222 -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no localhost

Password: password
Type ~.<enter> to exit
""")

Process.sleep(:infinity)
