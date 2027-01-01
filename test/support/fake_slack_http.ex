defmodule CloudScheduler.FakeSlackHttp do
  @moduledoc """
  Stands in for the network under `CloudScheduler.SlackNotifier`, so that its requests
  are tested without calling Slack. A test gives a function that answers each
  request, and gets the requests back.
  """
  @behaviour AWS.HTTPClient

  use Agent

  def start_link(_opts), do: Agent.start_link(fn -> {nil, []} end, name: __MODULE__)
  def reset, do: Agent.update(__MODULE__, fn _ -> {nil, []} end)

  @doc """
  Sets the function that answers. It gets a request and returns `{status, reply}`, with the
  headers as a third if there are any, or
  `{:error, reason}` when Slack can't be reached.
  """
  def answer(fun), do: Agent.update(__MODULE__, fn {_, requests} -> {fun, requests} end)

  @doc "Every request so far, oldest first."
  def requests, do: Agent.get(__MODULE__, fn {_, requests} -> Enum.reverse(requests) end)

  @impl true
  def request(method, url, body, headers, _options) do
    uri = URI.parse(url)
    headers = Map.new(headers)
    query = URI.decode_query(uri.query || "")
    input = if body == "", do: query, else: Jason.decode!(body)

    request = %{
      method: method,
      host: uri.host,
      path: uri.path,
      input: input,
      token: headers["authorization"],
      content_type: headers["content-type"]
    }

    answer =
      Agent.get_and_update(__MODULE__, fn {fun, requests} ->
        {fun, {fun, [request | requests]}}
      end)

    case answer.(request) do
      {:error, reason} ->
        {:error, reason}

      {status, reply, headers} ->
        {:ok, %{status_code: status, headers: headers, body: reply}}

      {status, reply} when is_binary(reply) ->
        {:ok, %{status_code: status, headers: [], body: reply}}

      {status, reply} ->
        {:ok, %{status_code: status, headers: [], body: Jason.encode!(reply)}}
    end
  end
end
