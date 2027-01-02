defmodule CloudSchedulerWeb.MeLive do
  @moduledoc """
  Someone's own account, which nobody else can open or change: where Slack finds them, and
  how long before a stop they are told. SPEC.md, section 8.
  """
  use CloudSchedulerWeb, :live_view

  import CloudSchedulerWeb.Help

  alias CloudScheduler.Accounts
  alias CloudScheduler.Accounts.{DirectAdmin, SlackContact, User}
  alias CloudScheduler.Settings
  alias CloudSchedulerWeb.Times

  @unfinished "That didn't finish. Try again. If this lasts, contact support."
  @no_slack "The app isn't connected to Slack yet. Contact support to have it set up."

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    direct? = DirectAdmin.email?(user.email)
    slack? = Settings.slack_bot_token() != nil

    socket =
      assign(socket,
        page_title: "Account",
        direct?: direct?,
        slack?: slack?,
        typed: SlackContact.shown(user),
        # Their name on Slack, once it has said who they are.
        name: nil,
        busy: if(slack? and not direct?, do: :look),
        result: if(slack?, do: nil, else: {:error, @no_slack}),
        minutes: User.warn_minutes(user),
        warn_result: nil
      )

    if connected?(socket) and socket.assigns.busy == :look,
      do: {:ok, start_async(socket, :look, fn -> SlackContact.look(user) end)},
      else: {:ok, socket}
  end

  # The page has no controls then, but anyone can send an event.
  @impl true
  def handle_event(_event, _params, %{assigns: %{direct?: true}} = socket), do: {:noreply, socket}

  def handle_event("change", %{"contact" => typed}, %{assigns: %{slack?: true}} = socket)
      when is_binary(typed),
      do: {:noreply, assign(socket, typed: typed, result: nil)}

  def handle_event("connect", _params, %{assigns: %{slack?: true, busy: nil}} = socket) do
    %{current_user: user, typed: typed} = socket.assigns

    {:noreply,
     socket
     |> assign(busy: :connect, result: nil)
     |> start_async(:connect, fn -> SlackContact.connect(user, typed) end)}
  end

  def handle_event("choose", %{"minutes" => text}, socket) do
    case Integer.parse(text) do
      {minutes, ""} -> {:noreply, assign(socket, minutes: minutes, warn_result: nil)}
      _other -> {:noreply, socket}
    end
  end

  def handle_event("save", _params, socket) do
    user = Accounts.get_user!(socket.assigns.current_user.email)

    case Accounts.set_warn_minutes(user, socket.assigns.minutes) do
      {:ok, user} ->
        before = Times.length_words(user.warn_minutes)
        text = "Saved. You get your message #{before} before a stop."
        {:noreply, assign(socket, current_user: user, warn_result: text)}

      # Only from something other than the page.
      {:error, _not_offered} ->
        {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:look, {:ok, {:ok, name}}, socket),
    do: {:noreply, assign(socket, busy: nil, name: name)}

  def handle_async(:look, {:ok, {:error, :not_found}}, socket),
    do: {:noreply, assign(socket, busy: nil)}

  def handle_async(:connect, {:ok, {:ok, user, name, wrong}}, socket) do
    {:noreply,
     assign(socket,
       busy: nil,
       current_user: user,
       typed: SlackContact.shown(user),
       name: name,
       result: if(wrong, do: {:error, wrong}, else: {:ok, "Test sent. Look for it in Slack."})
     )}
  end

  def handle_async(:connect, {:ok, {:error, :not_found}}, socket) do
    text = "Slack doesn't know that email or ID. Check it and try again."
    {:noreply, assign(socket, busy: nil, result: {:unknown, text})}
  end

  def handle_async(_what, {:ok, {:error, error}}, socket), do: {:noreply, failed(socket, error)}
  def handle_async(_what, {:exit, _logged}, socket), do: {:noreply, failed(socket, @unfinished)}

  defp failed(socket, error), do: assign(socket, busy: nil, result: {:error, error})

  defp changed?(%{typed: typed, current_user: user}),
    do: String.trim(typed) != SlackContact.shown(user)

  # While Slack is asked, the page expects what it said the last time.
  defp connected_before?(%{busy: :look, current_user: user}), do: user.slack_user_id != nil
  defp connected_before?(%{name: name}), do: name != nil

  defp choices(user, minutes) do
    [User.warn_minutes(user), minutes | User.warn_choices()] |> Enum.uniq() |> Enum.sort()
  end

  @impl true
  def render(%{direct?: true} = assigns) do
    ~H"""
    <Layouts.app page={:me} flash={@flash} current_user={@current_user}>
      <h1 class="text-2xl font-bold">Account</h1>
      <p id="no-account">Sign in to set up your account.</p>
    </Layouts.app>
    """
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        test?: connected_before?(assigns) and not changed?(assigns),
        same_time?: assigns.minutes == User.warn_minutes(assigns.current_user)
      )

    ~H"""
    <Layouts.app page={:me} flash={@flash} current_user={@current_user}>
      <div>
        <h1 class="text-2xl font-bold">Account</h1>
        <p class="wrap-anywhere">{@current_user.email}</p>
      </div>

      <section
        aria-labelledby="slack-heading"
        class="surface max-w-2xl rounded-lg border-2 border-base-content/50 p-6 max-sm:p-4"
      >
        <div class="flex items-start justify-between gap-4 min-h-14 max-sm:min-h-21">
          <h2 id="slack-heading" class="text-xl font-bold">Slack</h2>
          <p id="slack-state" aria-live="polite" class="flex gap-2 font-bold text-right">
            <%= cond do %>
              <% @busy == :look -> %>
                Checking Slack
              <% @name -> %>
                <.icon name="hero-check-circle-solid" class="size-7 shrink-0 text-success" />
                <span class="wrap-anywhere">Connected as {@name}</span>
              <% true -> %>
                <span class="size-6 m-0.5 shrink-0 rounded-full border-3 border-base-content/70" />
                Not connected
            <% end %>
          </p>
        </div>

        <form id="slack" phx-change="change">
          <%!-- Enter presses the first submit button, so this makes it do nothing. --%>
          <button type="submit" disabled hidden></button>
          <div class="flex items-center gap-2 mb-1">
            <label for="contact">Slack email or member ID</label>
            <.help id="help-member-id" about="your member ID" title="Your member ID">
              <:step>Open your profile in Slack.</:step>
              <:step>Press the three dots.</:step>
              <:step>Choose Copy member ID.</:step>
            </.help>
          </div>
          <input
            id="contact"
            type="text"
            name="contact"
            value={@typed}
            maxlength="250"
            phx-debounce="300"
            readonly={@busy == :connect}
            disabled={!@slack?}
            autocomplete="off"
            spellcheck="false"
            aria-invalid={match?({:unknown, _}, @result) && "true"}
            aria-describedby="result"
            class={["input w-full", match?({:unknown, _}, @result) && "input-error"]}
          />
          <button
            id="connect"
            type="button"
            phx-click="connect"
            disabled={@busy != nil or !@slack?}
            class={["btn w-72 max-w-full mt-4", if(@test?, do: "btn-plain", else: "btn-primary")]}
          >
            <%= cond do %>
              <% @busy == :connect -> %>
                Asking Slack
              <% @test? -> %>
                Send a test message
              <% true -> %>
                Connect and send a test
            <% end %>
          </button>
          <p
            id="result"
            aria-live="polite"
            class={[
              "min-h-14 max-sm:min-h-28 mt-3 font-bold wrap-anywhere",
              @result && elem(@result, 0) != :ok && "text-error"
            ]}
          >
            {@result && elem(@result, 1)}
          </p>
        </form>
      </section>

      <section
        aria-labelledby="warn-heading"
        class="surface max-w-2xl rounded-lg border-2 border-base-content/50 p-6 max-sm:p-4"
      >
        <h2 id="warn-heading" class="text-xl font-bold mb-3">Warning time</h2>
        <form id="warning" phx-change="choose">
          <button type="submit" disabled hidden></button>
          <label for="warn" class="block mb-1">Message me before an instance I locked or subscribed to stops</label>
          <div class="flex flex-wrap gap-3">
            <select
              id="warn"
              name="minutes"
              class="select w-72 max-w-full"
              aria-describedby="warn-result"
            >
              <option
                :for={minutes <- choices(@current_user, @minutes)}
                value={minutes}
                selected={minutes == @minutes}
              >
                {Times.length_words(minutes)} before
              </option>
            </select>
            <button
              id="save-warn"
              type="button"
              phx-click="save"
              disabled={@same_time?}
              class="btn btn-plain w-28"
            >
              Save
            </button>
          </div>
          <p id="warn-result" aria-live="polite" class="min-h-7 max-sm:min-h-14 mt-3 font-bold">
            {@warn_result || if @same_time?, do: "No changes to save."}
          </p>
        </form>
      </section>
    </Layouts.app>
    """
  end
end
