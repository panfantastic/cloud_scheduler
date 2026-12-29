defmodule CloudSchedulerWeb.Times do
  @moduledoc "Times in the viewer's own time zone, in short words such as \"today at 12:00\"."

  @doc "Reads as part of a sentence. The year shows only when it isn't this one."
  def phrase(at, now, zone) do
    "#{day(at, now, zone)} at #{Calendar.strftime(DateTime.shift_zone!(at, zone), "%H:%M")}"
  end

  @doc "The same, to the second."
  def exact(at, now, zone) do
    "#{day(at, now, zone)} at #{Calendar.strftime(DateTime.shift_zone!(at, zone), "%H:%M:%S")}"
  end

  @doc "The day alone, such as \"tomorrow\" or \"on Sat 2 Jan\"."
  def day(at, now, zone) do
    today = now |> DateTime.shift_zone!(zone) |> DateTime.to_date()
    at |> DateTime.shift_zone!(zone) |> DateTime.to_date() |> day_words(today)
  end

  defp day_words(day, today) do
    case Date.diff(day, today) do
      0 -> "today"
      1 -> "tomorrow"
      -1 -> "yesterday"
      _far when day.year == today.year -> "on #{Calendar.strftime(day, "%a %-d %b")}"
      _far -> "on #{Calendar.strftime(day, "%a %-d %b %Y")}"
    end
  end

  @doc "Short enough for a button: \"18:00\", \"18:00 tomorrow\" or \"18:00, 2 January\"."
  def until(at, now, zone) do
    at = DateTime.shift_zone!(at, zone)
    today = now |> DateTime.shift_zone!(zone) |> DateTime.to_date()

    case Date.diff(DateTime.to_date(at), today) do
      0 -> Calendar.strftime(at, "%H:%M")
      1 -> Calendar.strftime(at, "%H:%M tomorrow")
      _far when at.year == today.year -> Calendar.strftime(at, "%H:%M, %-d %B")
      _far -> Calendar.strftime(at, "%H:%M, %-d %B %Y")
    end
  end

  @doc "The date and the time as form fields hold them."
  def to_fields(at, zone) do
    at = DateTime.shift_zone!(at, zone)
    {Calendar.strftime(at, "%Y-%m-%d"), Calendar.strftime(at, "%H:%M")}
  end

  @doc """
  The other way round, in UTC, or `:error`. When the clocks go back, a time that
  comes twice is the first one. A time that the clocks skip is the first after it.
  """
  def from_fields(date, time, zone) do
    # The calendar ends in 9999.
    with {:ok, %{year: year} = date} when year < 9999 <- Date.from_iso8601(date),
         {:ok, time} <- read_time(time) do
      case DateTime.new(date, time, zone) do
        {:ok, at} -> {:ok, utc(at)}
        {:ambiguous, first, _second} -> {:ok, utc(first)}
        {:gap, _before, first_valid} -> {:ok, utc(first_valid)}
      end
    else
      _error -> :error
    end
  end

  @doc """
  A time as someone types it, always on a 24-hour clock: "14:30", "9:30", "09.30" or
  "0930". Anything else is `:error`, so that "2:30 PM" can't become another time.
  """
  def read_time(text) do
    with [_all, hour, minute] <-
           Regex.run(~r/\A(?|(\d{1,2})[:.](\d\d)|(\d\d)(\d\d))\z/, String.trim(text)),
         {:ok, time} <- Time.new(String.to_integer(hour), String.to_integer(minute), 0) do
      {:ok, time}
    else
      _error -> :error
    end
  end

  @doc "Why a time can't be used, when something else has been typed."
  def not_a_time, do: "Type the time on a 24-hour clock, such as 14:30."

  defp utc(at), do: %{DateTime.shift_zone!(at, "Etc/UTC") | microsecond: {0, 6}}

  @doc "A length, such as \"1.5 hours\"."
  def length_words(1), do: "1 minute"
  def length_words(60), do: "1 hour"
  def length_words(minutes) when rem(minutes, 60) == 0, do: "#{div(minutes, 60)} hours"
  def length_words(30), do: "30 minutes"
  def length_words(minutes) when rem(minutes, 60) == 30, do: "#{minutes / 60} hours"
  def length_words(minutes), do: "#{minutes} minutes"

  @doc "Only the first letter, unlike `String.capitalize/1`."
  def capitalize(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
end
