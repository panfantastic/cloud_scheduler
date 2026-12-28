defmodule CloudSchedulerWeb.TimesTest do
  use ExUnit.Case

  alias CloudSchedulerWeb.Times

  test "S43 24-hour clock: the ways to type a time" do
    for {typed, time} <- [
          {"14:30", ~T[14:30:00]},
          {"00:00", ~T[00:00:00]},
          {"23:59", ~T[23:59:00]},
          {"9:30", ~T[09:30:00]},
          {"09.30", ~T[09:30:00]},
          {"0930", ~T[09:30:00]},
          {" 14:30 ", ~T[14:30:00]}
        ] do
      assert {typed, Times.read_time(typed)} == {typed, {:ok, time}}
    end
  end

  test "S43 24-hour clock: anything else is no time, and never a different one" do
    for typed <-
          ["", "2:30 PM", "2:30pm", "24:00", "25:00", "14:60", "14:3", "14", "930", "-1:30"] ++
            ["14:300", "14:30:00", "1:2:3", "noon"] do
      assert {typed, Times.read_time(typed)} == {typed, :error}
      assert Times.from_fields("2026-01-06", typed, "Etc/UTC") == :error
    end
  end
end
