# SPDX-FileCopyrightText: 2026 Frank Hunleth
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule NervesSSH.PBKDF2Test do
  use ExUnit.Case, async: true

  alias NervesSSH.PBKDF2

  test "verifies an OpenSSL PBKDF2-SHA256 vector" do
    hash =
      "pbkdf2_sha256$600000$00112233445566778899aabbccddeeff$gcP7MT74Z6xJ77jXqUSRPmhFhtWn6po5cEnG/ri+VGU="

    assert PBKDF2.verify?(hash, "password")
    refute PBKDF2.verify?(hash, "wrong")
    assert PBKDF2.normalize(hash) == hash

    custom = "pbkdf2_sha256$1000$salt$YywoEuRtRgQQK6dhjp1tfS+BKPYma0oDJk0qBGC33LM="

    assert {:ok, {:pbkdf2_sha256, "salt", 1_000, derived_key}} = PBKDF2.parse(custom)
    assert Base.encode64(derived_key) == "YywoEuRtRgQQK6dhjp1tfS+BKPYma0oDJk0qBGC33LM="
    assert PBKDF2.verify?(custom, "password")
  end

  test "salts plaintext passwords" do
    first = PBKDF2.normalize("password")
    second = PBKDF2.normalize("password")
    refute first == second
    assert PBKDF2.verify?(first, "password")
    refute PBKDF2.verify?(first, "wrong")
    assert PBKDF2.verify?(PBKDF2.hash("$5$literal"), "$5$literal")
  end

  test "rejects empty and nil passwords, including hashes of empty passwords" do
    empty_hash = "pbkdf2_sha256$1000$salt$lPtWrz6iLl0+0bBUCFsTbKMBt12LQGyALEiUefJzh8Y="

    refute PBKDF2.verify?(empty_hash, "")
    refute PBKDF2.verify?(PBKDF2.normalize(nil), "")
    refute PBKDF2.verify?(PBKDF2.normalize(""), "")
    assert_raise FunctionClauseError, fn -> PBKDF2.hash("") end
  end

  test "rejects malformed, unsupported and excessively costly hashes" do
    assert :error = PBKDF2.parse(nil)

    for hash <- [
          "pbkdf2_sha256$invalid",
          "pbkdf2_sha256$999$salt$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "pbkdf2_sha256$2000001$salt$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "pbkdf2_sha256$999999999999999999$salt$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "pbkdf2_sha256$600000$$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "pbkdf2_sha256$600000$salt$invalid",
          "$5$abc$6va2Z4O.keO7R84v9g0B9d2NkB7NOyTy0sMeQ5Z3LLA"
        ] do
      assert :error = PBKDF2.parse(hash)
      refute PBKDF2.verify?(hash, "password")
      refute PBKDF2.verify?(PBKDF2.normalize(hash), hash)
    end

    long = String.duplicate("x", 1_025)
    refute PBKDF2.verify?(PBKDF2.normalize("password"), long)
    refute PBKDF2.verify?(PBKDF2.normalize(long), long)
  end
end
