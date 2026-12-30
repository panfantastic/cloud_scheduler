defmodule CloudScheduler.Metrics.Text do
  @moduledoc """
  The text format that Prometheus and Alloy read, version 0.0.4.

  https://prometheus.io/docs/instrumenting/exposition_formats/
  """

  @prefix "cloud_scheduler_"

  @doc "Each metric is its name, its type, its help and its samples."
  def render(metrics), do: Enum.map(metrics, &metric/1)

  defp metric({name, type, help, samples}) do
    name = @prefix <> to_string(name)

    [
      ["# HELP ", name, " ", help, "\n# TYPE ", name, " ", to_string(type), "\n"],
      Enum.map(samples, &sample(name, &1))
    ]
  end

  defp sample(name, {labels, value}), do: line(name, labels, value)

  defp sample(name, {labels, buckets, sum, count}) do
    [
      for({bound, n} <- buckets, do: line(name <> "_bucket", labels ++ [le: bound], n)),
      line(name <> "_sum", labels, sum),
      line(name <> "_count", labels, count)
    ]
  end

  defp line(name, labels, value), do: [name, braces(labels), " ", to_string(value), "\n"]

  defp braces([]), do: []

  defp braces(labels) do
    pairs = for {key, value} <- labels, do: [to_string(key), "=\"", escape(value), "\""]
    ["{", Enum.intersperse(pairs, ","), "}"]
  end

  defp escape(value) do
    value
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
    |> String.replace("\n", "\\n")
  end
end
