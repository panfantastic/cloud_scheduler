defmodule CloudSchedulerWeb.MeLive do
  @moduledoc """
  Someone's own details, which nobody else can open or change: where Slack finds them.
  SPEC.md, section 8.
  """
  use CloudSchedulerWeb, :live_view

  alias CloudScheduler.Accounts
  alias CloudScheduler.Accounts.{DirectAdmin, SlackContact}
  alias CloudScheduler.Settings

  @unfinished "That didn't finish. Try again. If this lasts, contact support."

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    {:ok,
     assign(socket,
       page_title: "Your details",
       direct?: DirectAdmin.email?(user.email),
       slack?: Settings.slack_bot_token() != nil,
       typed: user.slack_contact || "",
       busy: nil,
       result: nil
     )}
  end

  @impl true
  def handle_event("change", %{"contact" => typed}, socket) when is_binary(typed),
    do: {:noreply, assign(socket, typed: typed, result: nil)}

  # The page has no buttons then, but anyone can send an event.
  def handle_event(_event, _params, %{assigns: %{direct?: direct?, slack?: slack?}} = socket)
      when direct? or not slack?,
      do: {:noreply, socket}

  def handle_event("save", _params, %{assigns: %{busy: nil}} = socket) do
    %{current_user: user, typed: typed} = socket.assigns
    {:noreply, begin(socket, :save, fn -> SlackContact.save(user, typed) end)}
  end

  def handle_event("test", _params, %{assigns: %{busy: nil}} = socket) do
    # Another tab may have saved something else.
    user = Accounts.get_user!(socket.assigns.current_user.email)
    socket = assign(socket, :current_user, user)

    if unchanged?(socket.assigns),
      do: {:noreply, begin(socket, :test, fn -> SlackContact.test(user) end)},
      else: {:noreply, assign(socket, result: {:error, "Save what you typed first."})}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp unchanged?(%{typed: typed, current_user: user}),
    do: String.trim(typed) == (user.slack_contact || "")

  # Slack may know them by now, and saving the same again asks it again.
  defp nothing_to_save?(%{result: {:error, _}}), do: false
  defp nothing_to_save?(assigns), do: unchanged?(assigns)

  defp begin(socket, what, fun),
    do: socket |> assign(busy: what, result: nil) |> start_async(what, fun)

  @impl true
  def handle_async(:save, {:ok, {:ok, user, name}}, socket) do
    {:noreply,
     assign(socket,
       busy: nil,
       current_user: user,
       typed: user.slack_contact || "",
       result: saved(user, name)
     )}
  end

  def handle_async(:save, {:ok, {:error, error}}, socket), do: {:noreply, failed(socket, error)}

  def handle_async(:test, {:ok, :ok}, socket) do
    text = "Sent. In Slack, look under Apps, or in your messages from Slackbot."
    {:noreply, assign(socket, busy: nil, result: {:ok, text})}
  end

  def handle_async(:test, {:ok, {:error, error}}, socket) do
    {:noreply, failed(socket, error)}
  end

  def handle_async(_what, {:exit, _logged}, socket), do: {:noreply, failed(socket, @unfinished)}

  defp failed(socket, error), do: assign(socket, busy: nil, result: {:error, error})

  defp saved(user, nil) do
    {:error,
     "Saved, but nobody on Slack has the email #{user.email}. " <>
       "Your warnings go to the instance's channel until you type another."}
  end

  defp saved(_user, name), do: {:ok, "Saved. Slack knows you as #{name}."}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <h1 class="text-2xl font-bold">Your details</h1>

      <section class="max-w-3xl space-y-4">
        <p :if={@direct?} id="no-details">
          You are connected straight from an admin network, so the app doesn't know who you are. To
          get warnings yourself, open the app through its sign-in page.
        </p>
        <p :if={!@direct?}>
          You are signed in as <b class="wrap-anywhere">{@current_user.email}</b>.
        </p>

        <h2 class="text-lg font-bold">Slack</h2>
        <p>
          Before an instance stops, the app sends a direct message to the person who last started it
          or changed its stop time.
        </p>
        <p :if={!@slack?} id="no-slack">
          The app isn't connected to Slack yet, so it sends no warnings. Contact support to have it set
          up.
        </p>

        <form :if={@slack? and !@direct?} id="slack" phx-change="change">
          <%!-- Enter presses the first submit button, so this makes it do nothing. --%>
          <button type="submit" disabled hidden></button>
          <label for="contact" class="font-bold">Your email or member ID on Slack</label>
          <p id="help-contact">
            Leave this empty if you use <span class="wrap-anywhere">{@current_user.email}</span>
            on Slack too. To find your member ID, open your profile in Slack, click the More button,
            and choose Copy member ID.
          </p>
          <input
            id="contact"
            type="text"
            name="contact"
            value={@typed}
            maxlength="250"
            phx-debounce="300"
            readonly={@busy != nil}
            autocomplete="off"
            spellcheck="false"
            aria-describedby="help-contact result"
            class="input w-full max-w-md mt-2"
          />
          <div class="flex flex-wrap gap-3 mt-4">
            <button
              id="save"
              type="button"
              phx-click="save"
              disabled={@busy != nil or nothing_to_save?(assigns)}
              class="btn btn-primary w-44"
            >
              {if @busy == :save, do: "Checking", else: "Save"}
            </button>
            <button
              id="test"
              type="button"
              phx-click="test"
              disabled={@busy != nil}
              class="btn btn-plain w-60"
            >
              {if @busy == :test, do: "Sending", else: "Send a test message"}
            </button>
          </div>
          <p
            id="result"
            aria-live="polite"
            class={[
              "min-h-21 max-sm:min-h-35 mt-3 font-bold wrap-anywhere",
              match?({:error, _}, @result) && "text-error"
            ]}
          >
            <%= cond do %>
              <% @result -> %>
                {elem(@result, 1)}
              <% @busy == nil and unchanged?(assigns) -> %>
                No changes to save.
              <% true -> %>
            <% end %>
          </p>
        </form>
      </section>
    </Layouts.app>
    """
  end
end
