# SPDX-FileCopyrightText: 2020 Frank Hunleth
#
# SPDX-License-Identifier: Apache-2.0
#
import Config

# Specifying PBKDF2 iterations here exercises the optional GenServer startup
# logic. 600_000 is the default.
config :nerves_ssh, pbkdf2_iterations: 600_000

config :nerves_runtime,
  target: "host"

config :nerves_runtime, Nerves.Runtime.KV.Mock, %{"nerves_fw_devpath" => "/dev/will_not_work"}
