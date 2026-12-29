defmodule CloudScheduler.Scheduling.CronFuzzTest do
  @moduledoc """
  Throws many generated lines at the cron parser. Whatever comes in, it must answer with a
  cron or a plain-text reason, never raise an odd error, and never take long: the length
  guard has to hold for every shape, not only the hand-picked ones.
  """
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias CloudScheduler.Scheduling.Cron

  # Tokens a cron field can hold, plus ones made to stress the parser: huge ranges and
  # steps, letters, a zero step, and the long comma lists that round one abused.
  defp token do
    one_of([
      member_of([
        "*",
        "0",
        "59",
        "1-5",
        "*/2",
        "jan",
        "mon",
        "0-59/1",
        "*/0",
        "1-100000",
        "a",
        "",
        "60",
        "-1"
      ]),
      map(integer(0..999_999), &to_string/1),
      # A comma list of up to many values, the DoS shape.
      map(list_of(integer(0..9), min_length: 1, max_length: 80), &Enum.join(&1, ","))
    ])
  end

  defp cron_like do
    gen all(fields <- list_of(token(), min_length: 1, max_length: 7)) do
      Enum.join(fields, " ")
    end
  end

  property "any line gives a cron or a plain reason, never a raise" do
    check all(
            line <- one_of([string(:printable, max_length: 300), cron_like()]),
            max_runs: 500
          ) do
      case Cron.parse(line) do
        {:ok, %Cron{text: text, expressions: exprs}} ->
          assert is_binary(text)
          assert is_list(exprs)

        {:error, message} ->
          assert is_binary(message)
      end
    end
  end

  property "parsing is always quick, whatever the line" do
    check all(
            line <- one_of([string(:printable, max_length: 300), cron_like()]),
            max_runs: 500
          ) do
      {micros, _result} = :timer.tc(fn -> Cron.parse(line) end)
      # Generous: a single parse should be milliseconds, never seconds.
      assert micros < 200_000, "a #{byte_size(line)}-byte line took #{div(micros, 1000)} ms"
    end
  end

  property "the bang version raises for what parse refuses, and returns the struct otherwise" do
    check all(
            line <- one_of([string(:printable, max_length: 300), cron_like()]),
            max_runs: 300
          ) do
      case Cron.parse(line) do
        {:ok, cron} -> assert Cron.parse!(line) == cron
        {:error, _} -> assert_raise ArgumentError, fn -> Cron.parse!(line) end
      end
    end
  end

  property "a line over the limit is always refused, whatever it holds" do
    check all(filler <- string(:printable, min_length: 101, max_length: 5_000)) do
      assert {:error, message} = Cron.parse(filler)
      # Either too long, or not five fields - never accepted, never a crash.
      assert is_binary(message)
    end
  end
end
