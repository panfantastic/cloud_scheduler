defmodule CloudSchedulerWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use CloudSchedulerWeb, :html

  alias CloudSchedulerWeb.TestUsers

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :current_user, :map, required: true, doc: "the signed-in user"

  attr :page, :atom,
    default: nil,
    values: [nil, :instances, :accounts, :settings, :me],
    doc: "the one of the navigation that this belongs to"

  slot :inner_block, required: true

  def app(assigns) do
    admin? = CloudScheduler.Settings.account_admin?(assigns.current_user.email)
    assigns = assign(assigns, :admin?, admin?)

    ~H"""
    <.test_users current_user={@current_user} />
    <header class="navbar flex-wrap gap-y-2 px-4 sm:px-6 lg:px-8 border-b border-base-300">
      <div class="flex-1 max-sm:basis-full flex flex-wrap items-center gap-x-6">
        <span class="font-semibold">Instance scheduler</span>
        <nav class="flex flex-wrap gap-x-4 gap-y-1 text-sm">
          <.nav_link to={~p"/"} current?={@page == :instances}>Instances</.nav_link>
          <.nav_link :if={@admin?} to={~p"/accounts"} current?={@page == :accounts}>
            Provider accounts
          </.nav_link>
          <.nav_link :if={@admin?} to={~p"/settings"} current?={@page == :settings}>
            Settings
          </.nav_link>
          <.nav_link to={~p"/me"} current?={@page == :me}>Account</.nav_link>
        </nav>
      </div>
      <div class="flex-none flex items-center gap-4">
        <span id="current-user" class="text-sm">{@current_user.email}</span>
        <.theme_toggle />
      </div>
    </header>

    <main class="px-4 py-8 sm:px-6 lg:px-8 space-y-4">
      {render_slot(@inner_block)}
    </main>

    <.flash_group flash={@flash} />
    """
  end

  attr :to, :string, required: true
  attr :current?, :boolean, required: true
  slot :inner_block, required: true

  # Not in bold when it is the current one, because then the others would move.
  defp nav_link(assigns) do
    ~H"""
    <.link
      navigate={@to}
      aria-current={@current? && "page"}
      class={["link", if(@current?, do: "decoration-3 underline-offset-4", else: "link-hover")]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  @doc "The strip of a test copy, and nothing in any other."
  attr :current_user, :map, required: true

  # Every button is always there, and before the text, so that switching moves none.
  def test_users(assigns) do
    assigns =
      assign(assigns,
        users: CloudScheduler.Settings.test_users(),
        yourself?: TestUsers.yourself?(assigns.current_user)
      )

    ~H"""
    <form
      :if={@users != []}
      id="test-users"
      action={~p"/test-user"}
      method="post"
      class="flex flex-wrap items-center gap-x-6 gap-y-2 px-4 py-3 sm:px-6 lg:px-8 border-b-2 border-warning bg-warning/20"
    >
      <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
      <b>Test copy</b>
      <div role="group" aria-label="Act as" class="flex flex-wrap gap-2">
        <.act_as email="" chosen?={@yourself?}>Yourself</.act_as>
        <.act_as :for={email <- @users} email={email} chosen?={email == @current_user.email}>
          {email}
        </.act_as>
      </div>
      <p class="wrap-anywhere">
        You are acting as <b>{if @yourself?, do: "yourself, an admin", else: @current_user.email}</b>.
      </p>
    </form>
    """
  end

  attr :email, :string, required: true
  attr :chosen?, :boolean, required: true
  slot :inner_block, required: true

  defp act_as(assigns) do
    ~H"""
    <button
      name="email"
      value={@email}
      aria-pressed={to_string(@chosen?)}
      class={[
        "btn border-2! font-bold! wrap-anywhere",
        if(@chosen?, do: "btn-primary", else: "btn-plain")
      ]}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("Can't reach the scheduler")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Trying again. If this lasts, check your connection.")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("The scheduler had a problem")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Trying again. If this lasts, contact support.")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
