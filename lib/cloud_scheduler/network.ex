defmodule CloudScheduler.Network do
  @moduledoc """
  IPv4 and IPv6 networks, written as an address or a CIDR such as `10.0.0.0/8`.
  """

  import Bitwise

  @doc "`:error` for anything unreadable, and for a /0, which would be everyone."
  def parse(text) do
    {address, prefix} =
      case String.split(text, "/", parts: 2) do
        [address, prefix] -> {address, prefix}
        [address] -> {address, nil}
      end

    with {:ok, ip} <- address |> String.to_charlist() |> :inet.parse_strict_address(),
         # An IPv4 address in IPv6 form would never match, so it isn't accepted.
         true <- plain(ip) == ip,
         size = bits(ip),
         {prefix, ""} when prefix in 1..size//1 <- Integer.parse(prefix || "#{size}") do
      {:ok, {ip, prefix}}
    else
      _ -> :error
    end
  end

  @doc "Whether the address is in any of these networks, given as text."
  def member?(ip, networks) do
    ip = plain(ip)

    Enum.any?(networks, fn text ->
      {:ok, {network, prefix}} = parse(text)
      rest = bits(network) - prefix
      bits(ip) == bits(network) and number(ip) >>> rest == number(network) >>> rest
    end)
  end

  @doc "The address as people write it."
  def to_text(ip) do
    case ip |> plain() |> :inet.ntoa() do
      {:error, _} -> "unknown"
      text -> to_string(text)
    end
  end

  # How IPv4 connections look on a socket that listens for IPv6 too.
  defp plain({0, 0, 0, 0, 0, 0xFFFF, high, low}),
    do: {high >>> 8, high &&& 0xFF, low >>> 8, low &&& 0xFF}

  defp plain(ip), do: ip

  defp bits(ip) when tuple_size(ip) == 4, do: 32
  defp bits(ip) when tuple_size(ip) == 8, do: 128
  # Not a network address, such as a Unix socket's.
  defp bits(_other), do: 0

  defp number(ip) do
    part = if tuple_size(ip) == 4, do: 8, else: 16
    ip |> Tuple.to_list() |> Enum.reduce(0, &((&2 <<< part) + &1))
  end
end
