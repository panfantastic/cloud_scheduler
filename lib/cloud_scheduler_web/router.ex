defmodule CloudSchedulerWeb.Router do
  use CloudSchedulerWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {CloudSchedulerWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", CloudSchedulerWeb do
    pipe_through :browser

    live "/", InstancesLive
    live "/instances/:id", InstanceLive
    live "/accounts", AccountsLive, :index
    live "/accounts/new", AccountsLive, :new
    live "/accounts/:id/edit", AccountsLive, :edit
    live "/accounts/:id/events", EventsLive
    live "/settings", SettingsLive
    live "/settings/list", ListSettingsLive
    live "/me", MeLive
    post "/test-user", TestUsers, :switch
  end

  # Without the session's checks, because the browser asks for this and shows nothing.
  get "/signed-in", CloudSchedulerWeb.SignedIn, :show

  scope "/api" do
    pipe_through :api
    forward "/", CloudSchedulerWeb.ApiRouter
  end
end
