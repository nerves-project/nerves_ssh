# SPDX-FileCopyrightText: 2026 Frank Hunleth
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule NervesSSH.PBKDF2 do
  @moduledoc """
  Creates and verifies PBKDF2-SHA256 password hashes
  """

  @iterations 600_000
  @allowed_iterations 1000..2_000_000
  @max_password_bytes 1_024
  @prefix "pbkdf2_sha256$"
  @invalid @prefix <> "invalid"
  @record ~r/\Apbkdf2_sha256\$([0-9]{1,7})\$([a-zA-Z0-9]{1,64})\$([a-zA-Z0-9+\/]{43}=)\z/

  @doc false
  @spec normalize(String.t() | nil) :: String.t()
  def normalize(@prefix <> _ = hash), do: hash
  def normalize("$5$" <> _), do: @invalid

  def normalize(password)
      when is_binary(password) and byte_size(password) in 1..@max_password_bytes do
    hash(password)
  end

  def normalize(_), do: @invalid

  @doc false
  @spec normalize_hash(String.t()) :: String.t()
  def normalize_hash(@prefix <> _ = hash), do: hash
  def normalize_hash(_), do: @invalid

  @doc """
  Create a salted PBKDF2-SHA256 hash from a password

  Passwords must be between 1 and 1024 bytes.
  """
  @spec hash(String.t(), pos_integer()) :: String.t()
  def hash(password, iterations \\ default_iterations())
      when is_binary(password) and byte_size(password) in 1..@max_password_bytes and
             iterations in @allowed_iterations do
    salt = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
    derived = :crypto.pbkdf2_hmac(:sha256, password, salt, iterations, 32)
    "#{@prefix}#{iterations}$#{salt}$#{Base.encode64(derived)}"
  end

  @doc false
  @spec default_iterations() :: pos_integer()
  def default_iterations() do
    case Application.get_env(:nerves_ssh, :pbkdf2_iterations) do
      iterations when is_integer(iterations) and iterations in @allowed_iterations ->
        iterations

      _ ->
        @iterations
    end
  end

  @doc """
  Decode the string form of a PBKDF2-SHA256 password hash.

  Returns `{:ok, {:pbkdf2_sha256, salt, rounds, derived_key}}` on success or
  `:error` for an invalid or unsupported hash. Use the decoded values with
  `:crypto.pbkdf2_hmac/5` to verify a password.
  """
  @spec parse(String.t() | nil) ::
          {:ok, {:pbkdf2_sha256, binary(), pos_integer(), binary()}} | :error
  def parse(hash) when is_binary(hash) and byte_size(hash) <= 160 do
    with [_, rounds_string, salt, encoded] <- Regex.run(@record, hash),
         {rounds, ""} when rounds in @allowed_iterations <- Integer.parse(rounds_string),
         {:ok, expected} when byte_size(expected) == 32 <- Base.decode64(encoded) do
      {:ok, {:pbkdf2_sha256, salt, rounds, expected}}
    else
      _ -> :error
    end
  end

  def parse(_), do: :error

  @doc false
  @spec verify?(String.t() | nil, String.t() | nil) :: boolean()
  def verify?(hash, password) do
    with true <- is_binary(password),
         true <- byte_size(password) in 1..@max_password_bytes,
         {:ok, {:pbkdf2_sha256, salt, rounds, expected}} <- parse(hash) do
      actual = :crypto.pbkdf2_hmac(:sha256, password, salt, rounds, 32)
      :crypto.hash_equals(expected, actual)
    else
      _ ->
        # Match the configured hash cost for failed checks.
        x = :crypto.pbkdf2_hmac(:sha256, "*", "nerves-ssh-dummy-salt", default_iterations(), 32)
        _ = :crypto.hash_equals(<<0::256>>, x)
        false
    end
  end
end
