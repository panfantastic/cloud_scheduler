defmodule CloudSchedulerWeb.TagInjectionTest do
  @moduledoc """
  Instance names and tags come from the cloud, where someone else may set them. They are
  shown on the list and the instance page, so a value made to be markup must come out as
  text, never as a live tag or attribute.
  """
  use CloudSchedulerWeb.ConnCase

  @payloads [
    ~s|<script>alert(document.cookie)</script>|,
    ~s|"><img src=x onerror=alert(1)>|,
    ~s|</textarea><svg onload=alert(1)>|,
    ~s|{{7*7}} ${7*7} <%= 7*7 %>|
  ]

  setup %{conn: conn} do
    put_setting(:account_admin_emails, [])
    account()
    {:ok, conn: signed_in(conn, "sam@example.com")}
  end

  test "a hostile instance name is shown as text, not markup", %{conn: conn} do
    cloud_instance("i-1", tags: %{"Name" => Enum.join(@payloads, " ")})
    CloudScheduler.Inventory.Poller.poll_all()
    id = seen("i-1").id

    for path <- ["/", "/instances/#{id}"] do
      html = conn |> get(path) |> html_response(200)

      refute html =~ "<script>alert(document.cookie)</script>"
      refute html =~ "<img src=x onerror=alert(1)>"
      refute html =~ "<svg onload=alert(1)>"
      # The text is still there, escaped.
      assert html =~ "alert(document.cookie)"
      # No template engine evaluated the expressions: the literals survive as text.
      assert html =~ "{{7*7}}"
      assert html =~ "&lt;%= 7*7 %&gt;"
    end
  end

  test "a hostile tag value is shown as text on the instance page, not markup", %{conn: conn} do
    cloud_instance("i-1",
      tags: %{"Name" => "web", "Env" => ~s|<script>alert(2)</script>|, ~s|<b>k</b>| => "v"}
    )

    CloudScheduler.Inventory.Poller.poll_all()
    html = conn |> get("/instances/#{seen("i-1").id}") |> html_response(200)

    # Both the tag's value and a tag's own key are escaped.
    refute html =~ "<script>alert(2)</script>"
    assert html =~ "alert(2)"
    refute html =~ "<b>k</b>"
  end
end
