defmodule CloudScheduler.Inventory.EventsFuzzTest do
  @moduledoc """
  Throws generated queue messages at the handler: hostile instance ids, unknown accounts
  and regions, odd kinds, and tag-change payloads. Whoever can write to a queue is not
  trusted, so every shape must be handled or dropped, never crash the batch.
  """
  use CloudScheduler.DataCase
  use ExUnitProperties

  alias CloudScheduler.FakeEventSource
  alias CloudScheduler.Inventory.Events

  @moduletag :capture_log

  @main "111111111111"

  setup do
    put_setting(:account_admin_emails, [])
    account()
    at("10:00")
    cloud_instance("i-1", state: :running)
    CloudScheduler.Inventory.Poller.poll_all()
    :ok
  end

  defp nasty_string do
    one_of([
      string(:printable, max_length: 60),
      member_of([
        "i-1",
        "<script>alert(1)</script>",
        "'; DROP TABLE instances;--",
        "../../etc/passwd",
        String.duplicate("a", 300),
        "😀🙈",
        ""
      ])
    ])
  end

  property "any generated event is handled or dropped, never a crashed batch" do
    check all(
            instance_id <- nasty_string(),
            account_ref <- one_of([constant(@main), constant(nil), nasty_string()]),
            region <- member_of(["eu-west-1", "us-east-1", "../x", ""]),
            kind <- member_of([:state_change, :tag_change, :other, :made_up]),
            detail <- one_of([constant(nil), nasty_string()]),
            max_runs: 300
          ) do
      FakeEventSource.reset()

      event =
        FakeEventSource.event(account_ref, region, instance_id, kind: kind, detail: detail)

      FakeEventSource.send_events("queue", [event])

      assert {:ok, 1} = Events.handle_batch(queue())
    end
  end

  property "a storm of repeated and mixed events is handled as a batch" do
    check all(
            events <-
              list_of(
                tuple({nasty_string(), member_of([:state_change, :tag_change, :other])}),
                min_length: 1,
                max_length: 20
              ),
            max_runs: 100
          ) do
      FakeEventSource.reset()

      built =
        for {id, kind} <- events,
            do: FakeEventSource.event(@main, "eu-west-1", id, kind: kind)

      FakeEventSource.send_events("queue", built)
      assert {:ok, count} = Events.handle_batch(queue())
      assert count == length(built)
    end
  end
end
