defmodule CloudSchedulerWeb.Older do
  @moduledoc """
  A list with the newest first, and older ones when someone asks.

  It remembers the oldest one that is shown, and not how many. So one that comes in on top
  never takes another away at the end.
  """

  @page 50

  @type shown :: %{items: [map()], from: integer() | nil, more?: boolean()}

  @doc "Reads what is shown now again. `read` takes the options of a query."
  @spec again((keyword() -> [map()]), shown() | nil) :: shown()
  def again(read, %{from: from}) when from != nil do
    %{
      items: read.(filter: [id: [gte: from]]),
      from: from,
      more?: read.(filter: [id: [lt: from]], limit: 1) != []
    }
  end

  def again(read, _nothing_yet), do: page(read, [])

  @doc "The same, and the next page of older ones."
  @spec more((keyword() -> [map()]), shown()) :: shown()
  def more(read, %{from: nil}), do: page(read, [])

  def more(read, %{from: from}) do
    # The end can have been tidied away since.
    next = page(read, filter: [id: [lt: from]])
    again(read, %{from: next.from || from})
  end

  defp page(read, query) do
    # One more than fits, to know whether there are older ones.
    {items, rest} = read.([limit: @page + 1] ++ query) |> Enum.split(@page)
    last = List.last(items)
    %{items: items, from: last && last.id, more?: rest != []}
  end
end
