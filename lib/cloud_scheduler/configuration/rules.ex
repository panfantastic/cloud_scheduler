defmodule CloudScheduler.Configuration.Rules do
  @moduledoc "Which settings can be changed in the app, and to what. SPEC.md, section 8."

  alias CloudScheduler.AlertChannels

  # The least and the most. Each name ends with its unit.
  @numbers [
    default_run_minutes: {1, 30 * 24 * 60},
    warn_minutes: {2, 24 * 60},
    quiet_poll_minutes: {1, 12 * 60},
    full_poll_minutes: {1, 24 * 60},
    action_first_wait_minutes: {1, 60},
    action_give_up_minutes: {2, 4 * 60},
    event_log_days: {1, 366},
    run_history_days: {1, 366}
  ]

  def names,
    do:
      Keyword.keys(@numbers) ++
        [:default_timezone, :default_slack_channel, :channel_tag_key, :silence_tag_key]

  # The longest that AWS allows:
  # https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/Using_Tags.html
  @no_tag_key "Type the key of one tag, with at most 128 characters."

  @doc "The only thing that can be wrong with the key of a tag."
  def no_tag_key, do: @no_tag_key

  @doc "How the key of a tag is kept: nil if there is none."
  def tag_key(text) do
    case String.trim(text) do
      "" -> nil
      key -> key
    end
  end

  @doc "Turns the text of every setting into values, or says what is wrong with which."
  def read(texts) do
    results = Map.new(texts, fn {name, text} -> {name, read(name, String.trim(text))} end)
    values = for {name, {:ok, value}} <- results, into: %{}, do: {name, value}
    errors = for {name, {:error, error}} <- results, into: %{}, do: {name, error}
    errors = Map.merge(together(values), errors)
    if errors == %{}, do: {:ok, values}, else: {:error, errors}
  end

  defp read(:default_timezone, text) do
    if match?({:ok, _}, DateTime.now(text)),
      do: {:ok, text},
      else: {:error, "Choose a time zone."}
  end

  defp read(:default_slack_channel, text) do
    name = AlertChannels.clean(text)
    if error = AlertChannels.mistake(name), do: {:error, error}, else: {:ok, name}
  end

  defp read(name, text) when name in [:channel_tag_key, :silence_tag_key] do
    key = tag_key(text)
    if key && String.length(key) > 128, do: {:error, @no_tag_key}, else: {:ok, key}
  end

  defp read(name, text) do
    {least, most} = Keyword.fetch!(@numbers, name)

    case Integer.parse(text) do
      {value, ""} when value in least..most//1 -> {:ok, value}
      _wrong -> {:error, "Type a whole number from #{least} to #{most}."}
    end
  end

  # Those that depend on each other. One with a mistake of its own isn't compared.
  defp together(values) do
    for {name, true, error} <- [
          quiet(values),
          full(values),
          give_up(values)
        ],
        into: %{},
        do: {name, error}
  end

  defp quiet(%{quiet_poll_minutes: quiet, warn_minutes: warn}) do
    {:quiet_poll_minutes, quiet * 2 > warn,
     "Type at most #{div(warn, 2)}, which is half the warning time."}
  end

  defp quiet(_values), do: nil

  defp full(%{quiet_poll_minutes: quiet, full_poll_minutes: full}) do
    {:full_poll_minutes, full < quiet,
     "Type at least #{quiet}, as long as the time of hearing nothing."}
  end

  defp full(_values), do: nil

  defp give_up(%{action_first_wait_minutes: first, action_give_up_minutes: give_up}) do
    {:action_give_up_minutes, give_up <= first,
     "Type at least #{first + 1}, longer than the wait before trying again."}
  end

  defp give_up(_values), do: nil
end
