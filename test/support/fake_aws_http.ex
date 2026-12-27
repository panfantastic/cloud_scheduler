defmodule CloudScheduler.FakeAwsHttp do
  @moduledoc """
  Stands in for the network under the AWS library, so that the real request
  building and reply parsing are tested without calling AWS. A test gives a
  function that answers each request, and gets the requests back.
  """
  @behaviour AWS.HTTPClient

  use Agent

  def start_link(_opts), do: Agent.start_link(fn -> {nil, []} end, name: __MODULE__)
  def reset, do: Agent.update(__MODULE__, fn _ -> {nil, []} end)

  @doc "Sets the function that answers. It gets a request and returns `{status, body}`."
  def answer(fun), do: Agent.update(__MODULE__, fn {_, requests} -> {fun, requests} end)

  @doc "Every request so far, oldest first."
  def requests, do: Agent.get(__MODULE__, fn {_, requests} -> Enum.reverse(requests) end)

  def own_credentials, do: %{access_key_id: "OWN", secret_access_key: "secret", token: "own"}

  @impl true
  def request(:post, url, body, headers, _options) do
    headers = Map.new(headers, fn {name, value} -> {String.downcase(name), value} end)
    body = IO.iodata_to_binary(body)

    input =
      if headers["content-type"] =~ "json", do: Jason.decode!(body), else: URI.decode_query(body)

    [_, key] = Regex.run(~r"Credential=(\w+)/", headers["authorization"])

    request = %{
      host: URI.parse(IO.iodata_to_binary(url)).host,
      action: input["Action"] || headers["x-amz-target"],
      input: input,
      key: key
    }

    answer =
      Agent.get_and_update(__MODULE__, fn {fun, requests} ->
        {fun, {fun, [request | requests]}}
      end)

    {status, reply} = answer.(request)
    {:ok, %{status_code: status, headers: [], body: reply}}
  end
end
