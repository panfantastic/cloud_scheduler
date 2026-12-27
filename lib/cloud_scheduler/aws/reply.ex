defmodule CloudScheduler.AWS.Reply do
  @moduledoc "Turns AWS's failures into a line that a person can act on."

  @doc "The error as text. Text is returned as it is."
  def error(message) when is_binary(message), do: message

  def error({:unexpected_response, %{status_code: status, body: body}}) do
    case code_and_message(body) do
      {nil, _} -> "AWS answered with HTTP status #{status}"
      {code, nil} -> code
      {code, message} -> "#{code}: #{message}"
    end
  end

  def error(%{__exception__: true} = error), do: "Can't reach AWS: #{Exception.message(error)}"
  def error(other), do: "Can't reach AWS: #{inspect(other)}"

  @doc "AWS's own code for the error, such as `InvalidInstanceID.NotFound`."
  def code({:unexpected_response, %{body: body}}), do: body |> code_and_message() |> elem(0)
  def code(_other), do: nil

  # EC2 and STS answer in XML, SQS in JSON.
  defp code_and_message("{" <> _ = body) do
    case Jason.decode(body) do
      {:ok, reply} ->
        code = reply["__type"] && reply["__type"] |> String.split("#") |> List.last()
        {code, reply["message"] || reply["Message"]}

      _ ->
        {nil, nil}
    end
  end

  defp code_and_message(body) do
    {tag(body, "Code"), tag(body, "Message")}
  end

  defp tag(body, name) do
    case Regex.run(~r"<#{name}>(.*?)</#{name}>"s, body) do
      [_, text] -> unescape(text)
      nil -> nil
    end
  end

  defp unescape(text) do
    for {entity, character} <- [
          {"&lt;", "<"},
          {"&gt;", ">"},
          {"&quot;", "\""},
          {"&apos;", "'"},
          {"&amp;", "&"}
        ],
        reduce: text do
      text -> String.replace(text, entity, character)
    end
  end
end
