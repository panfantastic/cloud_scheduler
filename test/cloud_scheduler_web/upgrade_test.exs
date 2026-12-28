defmodule CloudSchedulerWeb.UpgradeTest do
  use CloudSchedulerWeb.ConnCase

  import Phoenix.LiveViewTest

  @now %{
    "assets/css/app.css" => "assets/css/app-1.css",
    "assets/js/app.js" => "assets/js/app-1.js"
  }

  setup do
    old = CloudSchedulerWeb.Endpoint.config(:cache_static_manifest_latest)
    latest(@now)

    on_exit(fn -> latest(old) end)
  end

  # What a build writes down about its files.
  defp latest(files),
    do: Phoenix.Config.put(CloudSchedulerWeb.Endpoint, :cache_static_manifest_latest, files)

  # What a tab sends when it connects: the files its page was loaded with.
  defp opened_with(conn, files), do: put_connect_params(conn, %{"_track_static" => files})

  defp tracked(html) do
    for file <- html |> LazyHTML.from_document() |> LazyHTML.query("[phx-track-static]"),
        do: List.first(LazyHTML.attribute(file, "href") ++ LazyHTML.attribute(file, "src"))
  end

  test "S55 upgraded meanwhile: the tab loads the same page again, once", %{conn: conn} do
    conn = signed_in(conn)

    for path <- ["/", "/?search=web", "/settings"] do
      old = conn |> get(path) |> html_response(200) |> tracked()
      assert [_stylesheet, _script] = old
      assert {:ok, _view, _html} = conn |> opened_with(old) |> live(path)

      latest(%{"assets/css/app-2.css" => "app-2-b.css", "assets/js/app-2.js" => "app-2-b.js"})
      assert {:error, {:redirect, %{to: ^path}}} = conn |> opened_with(old) |> live(path)

      latest(@now)
      new = conn |> get(path) |> html_response(200) |> tracked()
      assert {:ok, _view, _html} = conn |> opened_with(new) |> live(path)
    end
  end

  test "the changelog starts with this version" do
    [_, newest] = Regex.run(~r/^## (\S+)/m, File.read!("CHANGELOG.md"))
    assert newest == to_string(Application.spec(:cloud_scheduler, :vsn))
  end
end
