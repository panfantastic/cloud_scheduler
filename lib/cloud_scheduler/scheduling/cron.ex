defmodule CloudScheduler.Scheduling.Cron do
  @moduledoc """
  Five-field cron, read as the system's crontab reads it, in a time zone.

  A local time that the clocks skip counts as the first valid minute after the gap.
  One that comes twice counts only the first time.
  """

  alias Crontab.CronExpression.Parser
  alias Crontab.DateChecker
  alias Crontab.Scheduler

  @enforce_keys [:text, :expressions]
  defstruct [:text, :expressions]

  @names "minute, hour, day of the month, month and weekday"
  @months ~w(jan feb mar apr may jun jul aug sep oct nov dec)
  @weekdays ~w(sun mon tue wed thu fri sat)

  # Each field's name, first and last value, and names for its values. Weekday 7 is
  # Sunday, like 0.
  @fields [
    {"minute", 0, 59, %{}},
    {"hour", 0, 23, %{}},
    {"day of the month", 1, 31, %{}},
    {"month", 1, 12, @months |> Enum.with_index(1) |> Map.new()},
    {"weekday", 0, 7, @weekdays |> Enum.with_index() |> Map.new()}
  ]

  @part ~r"^(?:(?<all>\*)|(?<from>[0-9a-z]+)(?:-(?<to>[0-9a-z]+))?)(?:/(?<step>[0-9]+))?$"

  # A real five-field line is tiny. A longer one is a mistake, and must be refused before
  # any field is expanded into its values, so that it can't be used to burn CPU here or at
  # every later parse (the tick and the pages re-read the saved line).
  @max_length 100

  @days ~w(Mon Tue Wed Thu Fri Sat Sun)

  # The most that clocks go back anywhere is two hours. This leaves some room.
  @overlap 3 * 3600

  def parse(text) do
    fields = String.split(text)

    with :ok <- short_enough(text),
         :ok <- five(fields),
         {:ok, values} <- values(fields),
         {:ok, expressions} <- fields |> expressions(values) |> parse_all(),
         :ok <- possible(expressions) do
      {:ok, %__MODULE__{text: Enum.join(fields, " "), expressions: expressions}}
    end
  end

  def parse!(text) do
    case parse(text) do
      {:ok, cron} -> cron
      {:error, message} -> raise ArgumentError, message
    end
  end

  defp short_enough(text) when byte_size(text) <= @max_length, do: :ok

  defp short_enough(_text),
    do: {:error, "is too long. A cron line is short, such as 0 9 * * 1-5"}

  defp five(fields) when length(fields) == 5, do: :ok
  defp five(_fields), do: {:error, "needs five parts with spaces between: #{@names}"}

  # Works out every value here, and gives the library plain lists. The library
  # counts steps such as */2 from 0, and cron from the field's first value.
  defp values(fields) do
    fields
    |> Enum.zip(@fields)
    |> Enum.reduce_while({:ok, []}, fn {text, field}, {:ok, done} ->
      case field_values(String.downcase(text), field) do
        {:ok, values} -> {:cont, {:ok, done ++ [values]}}
        :error -> {:halt, {:error, "has a #{elem(field, 0)} that can't be read: #{text}"}}
      end
    end)
  end

  defp field_values(text, {name, first, last, _names} = field) do
    parts = text |> String.split(",") |> Enum.map(&part_values(&1, field))

    if :error in parts do
      :error
    else
      values =
        parts |> Enum.concat() |> Enum.map(&if(name == "weekday", do: rem(&1, 7), else: &1))

      values = values |> Enum.uniq() |> Enum.sort()
      last = if name == "weekday", do: 6, else: last
      {:ok, if(values == Enum.to_list(first..last), do: "*", else: Enum.join(values, ","))}
    end
  end

  defp part_values(part, {name, first, last, _names} = field) do
    with %{} = found <- Regex.named_captures(@part, part),
         {:ok, step} when step > 0 <- step(found["step"]),
         {:ok, from, to} when from <= to <- range(found, field, step_given?: found["step"] != "") do
      # A star is each weekday once.
      to = if name == "weekday" and found["all"] == "*", do: 6, else: to
      if from >= first and to <= last, do: Enum.to_list(from..to//step), else: :error
    else
      _wrong -> :error
    end
  end

  defp step(""), do: {:ok, 1}
  defp step(text), do: {:ok, String.to_integer(text)}

  defp range(%{"all" => "*"}, {_name, first, last, _names}, _opts), do: {:ok, first, last}

  defp range(%{"from" => from, "to" => ""}, {_name, _first, last, names}, opts) do
    with {:ok, from} <- value(from, names),
         do: {:ok, from, if(opts[:step_given?], do: last, else: from)}
  end

  defp range(%{"from" => from, "to" => to}, {_name, _first, _last, names}, _opts) do
    with {:ok, from} <- value(from, names), {:ok, to} <- value(to, names), do: {:ok, from, to}
  end

  defp value(text, names) do
    case {names, Integer.parse(text)} do
      {%{^text => value}, _} -> {:ok, value}
      {_names, {value, ""}} -> {:ok, value}
      _ -> :error
    end
  end

  # With both a day of the month and a weekday, crontab means either. The library
  # means both, so it gets them as two expressions.
  defp expressions([_, _, day_text, _, weekday_text], [minute, hour, day, month, weekday]) do
    if String.starts_with?(day_text, "*") or String.starts_with?(weekday_text, "*"),
      do: [[minute, hour, day, month, weekday]],
      else: [[minute, hour, day, month, "*"], [minute, hour, "*", month, weekday]]
  end

  defp parse_all(lists) do
    Enum.reduce_while(lists, {:ok, []}, fn fields, {:ok, parsed} ->
      case Parser.parse(Enum.join(fields, " ")) do
        {:ok, expression} -> {:cont, {:ok, parsed ++ [expression]}}
        {:error, message} -> {:halt, {:error, "is wrong: #{message}"}}
      end
    end)
  end

  defp possible(expressions) do
    if Enum.any?(
         expressions,
         &match?({:ok, _}, Scheduler.get_next_run_date(&1, ~N[2026-01-01 00:00:00]))
       ),
       do: :ok,
       else: {:error, "never comes, such as 31 February"}
  end

  @doc "The first time after `time`, in UTC."
  def next(%__MODULE__{} = cron, zone, time) do
    find(cron, zone, local(time, zone), &Scheduler.get_next_run_date/2, 1, fn found ->
      DateTime.after?(found, time)
    end)
  end

  @doc "The last time that isn't after `now`, in UTC."
  def latest(%__MODULE__{} = cron, zone, now) do
    from = now |> local(zone) |> NaiveDateTime.add(@overlap)

    find(cron, zone, from, &Scheduler.get_previous_run_date/2, -1, fn found ->
      not DateTime.after?(found, now)
    end)
  end

  defp find(cron, zone, from, search, step, wanted?) do
    cron.expressions
    |> Enum.map(&find_one(&1, zone, from, search, step, wanted?))
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      found when step > 0 -> Enum.min(found, DateTime)
      found -> Enum.max(found, DateTime)
    end
  end

  defp find_one(expression, zone, from, search, step, wanted?) do
    case search.(expression, from) do
      {:ok, local} ->
        found = to_utc(local, zone)

        if wanted?.(found) do
          found
        else
          find_one(
            expression,
            zone,
            NaiveDateTime.add(local, step, :minute),
            search,
            step,
            wanted?
          )
        end

      {:error, _none} ->
        nil
    end
  end

  defp local(time, zone) do
    naive = time |> DateTime.shift_zone!(zone) |> DateTime.to_naive()
    %{naive | second: 0, microsecond: {0, 0}}
  end

  defp to_utc(local, zone) do
    case DateTime.from_naive(local, zone) do
      {:ok, time} -> time
      {:ambiguous, first, _second} -> first
      {:gap, _before, first_valid} -> first_valid
    end
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.truncate(:second)
  end

  @doc "In plain words, such as \"Weekdays, 09:00 to 12:00\"."
  def describe(%__MODULE__{} = cron, minutes) do
    case weekly(cron) do
      {days, time} -> "#{day_words(days)}, #{span(time, minutes)}"
      nil -> "At cron times #{cron.text} for #{length_of(minutes)}"
    end
  end

  @doc """
  The weekdays and the time, such as `{["Mon", "Tue"], ~T[09:00:00]}`, or nil for a
  line that means anything more than that.
  """
  def weekly(%__MODULE__{expressions: [%{day: [:*], month: [:*]} = expression]}) do
    with %{minute: [minute], hour: [hour]} when is_integer(minute) and is_integer(hour) <-
           expression do
      {days_of(expression, hour, minute), Time.new!(hour, minute, 0)}
    else
      _several -> nil
    end
  end

  def weekly(_cron), do: nil

  @doc "The cron line for some weekdays and a time: the opposite of `weekly/1`."
  def line(days, %Time{hour: hour, minute: minute}) do
    weekdays =
      case Enum.filter(@days, &(&1 in days)) do
        @days ->
          "*"

        ~w(Mon Tue Wed Thu Fri) ->
          "1-5"

        some ->
          Enum.map_join(some, ",", &rem(Enum.find_index(@days, fn day -> day == &1 end) + 1, 7))
      end

    "#{minute} #{hour} * * #{weekdays}"
  end

  def days, do: @days

  defp days_of(expression, hour, minute) do
    # 5 January 2026 is a Monday.
    for n <- 0..6,
        day = Date.add(~D[2026-01-05], n),
        DateChecker.matches_date?(
          expression,
          NaiveDateTime.new!(day, Time.new!(hour, minute, 0))
        ),
        do: Enum.at(@days, n)
  end

  defp day_words(@days), do: "Every day"
  defp day_words(~w(Mon Tue Wed Thu Fri)), do: "Weekdays"
  defp day_words(~w(Sat Sun)), do: "Weekends"
  defp day_words(some), do: Enum.join(some, ", ")

  defp span(start, minutes) when minutes >= 24 * 60,
    do: "#{clock(start)} for #{length_of(minutes)}"

  defp span(start, minutes) do
    stop = Time.add(start, minutes, :minute)
    next_day = if Time.after?(stop, start), do: "", else: " the next day"
    "#{clock(start)} to #{clock(stop)}#{next_day}"
  end

  defp clock(time), do: Calendar.strftime(time, "%H:%M")

  def length_of(60), do: "1 hour"
  def length_of(minutes) when rem(minutes, 60) == 0, do: "#{div(minutes, 60)} hours"
  def length_of(1), do: "1 minute"
  def length_of(minutes), do: "#{minutes} minutes"
end
