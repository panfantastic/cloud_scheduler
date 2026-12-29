defmodule CloudSchedulerWeb.ErrorHTML do
  @moduledoc "The pages shown for errors. Most are only the status, as plain text."
  use CloudSchedulerWeb, :html

  # Only the accounts and settings pages answer with a 403.
  def render("403.html", assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>No access · Instance scheduler</title>
        <link rel="stylesheet" href={~p"/assets/css/app.css"} />
      </head>
      <body>
        <Layouts.test_users :if={user = @conn.assigns[:current_user]} current_user={user} />
        <main class="max-w-xl mx-auto px-4 py-16 space-y-4">
          <h1 class="text-2xl font-semibold">Only some people can see accounts and settings</h1>
          <p>
            Your email address isn't on the list. Whoever runs the app can add it to the
            <code>ACCOUNT_ADMIN_EMAILS</code> setting. You can still start, extend and stop instances.
          </p>
          <p><a href={~p"/"} class="link">Go to the instances</a></p>
        </main>
      </body>
    </html>
    """
  end

  def render("404.html", _assigns),
    do: "Not Found. There is no page at this address. Check it, or open the app's first page."

  def render("500.html", _assigns),
    do: "The app had a problem. Try again, and contact support if it happens again."

  # "400.html" becomes "Bad Request".
  def render(template, _assigns) do
    Phoenix.Controller.status_message_from_template(template)
  end
end
