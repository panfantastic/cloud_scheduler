defmodule CloudSchedulerWeb.SlackChannel do
  @moduledoc "The fields for a Slack channel, on Settings and on a provider account."
  use CloudSchedulerWeb, :html

  alias CloudScheduler.AlertChannels

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :label, :string, required: true
  attr :error, :string, default: nil
  attr :rest, :global
  attr :mistake, :string, default: nil, doc: "the longest error it can have"
  slot :inner_block, required: true, doc: "what it is for"

  @doc "A field for one channel, or for a tag. A mistake takes the place of the help, so nothing moves."
  def channel_field(assigns) do
    ~H"""
    <div>
      <label for={@id} class="font-bold">{@label}</label>
      <input
        id={@id}
        type="text"
        name={@name}
        value={@value}
        autocomplete="off"
        spellcheck="false"
        aria-invalid={@error && "true"}
        aria-describedby={"#{@id}-help #{@id}-error"}
        class={["w-full input mt-1", @error && "input-error"]}
        {@rest}
      />
      <div class="grid mt-1 *:[grid-area:1/1]">
        <p id={"#{@id}-help"} class={@error && "invisible"}>{render_slot(@inner_block)}</p>
        <%!-- Room for the mistake, which can need more lines than the help. --%>
        <p aria-hidden="true" class="invisible">{@mistake || AlertChannels.mistake()}</p>
        <p id={"#{@id}-error"} aria-live="polite" class="text-error">{@error}</p>
      </div>
    </div>
    """
  end

  attr :account, :map, required: true
  attr :default, :string, required: true

  @doc """
  What an account without a channel of its own depends on. The default channel can be set or
  taken away while someone reads the page, so both are as high as the longer one.
  """
  def routes_notice(assigns) do
    %{account: account, default: default} = assigns
    assigns = assign(assigns, :none?, account.override_default_channel or default == nil)

    ~H"""
    <div class={[
      "grid *:[grid-area:1/1] max-w-3xl p-3 rounded-lg border-2",
      if(@none?, do: "border-warning bg-warning/20", else: "border-base-300")
    ]}>
      <p data-role={@none? && "no-channel"} class={!@none? && "invisible"} aria-hidden={!@none?}>
        <b>No Slack channel.</b>
        If nobody has locked or subscribed to an instance here, and its tags name no channel, nobody is told before it stops. {AlertChannels.fix(
          @account.override_default_channel,
          @default
        )}
      </p>
      <p :if={!@none?} data-role="default-channel" class="wrap-anywhere">
        Slack alerts go to the default channel, {@default}.
      </p>
    </div>
    """
  end

  attr :tags, :string, required: true, doc: "each account's, when the page was opened"
  attr :settled?, :boolean, required: true
  slot :inner_block, doc: "what to do"

  @doc """
  Says that the accounts had different tags for a channel before an update, so that none is
  used now. Once one is chosen it is out of sight, but keeps its place.
  """
  def mixed_tags_notice(assigns) do
    ~H"""
    <div
      :if={@tags}
      data-role="mixed-tags"
      class={[
        "max-w-3xl my-3 p-3 rounded-lg border-2 border-warning bg-warning/20 space-y-2 wrap-anywhere",
        @settled? && "invisible"
      ]}
    >
      <p>
        <b>No tag names a Slack channel now.</b>
        Since version 0.31.0 there is one for all accounts, and yours had different ones: {@tags}.
        Until you choose, alerts go only to the default channel and the accounts' specific ones.
      </p>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :account_name, :string, required: true
  attr :specific, :string, required: true
  attr :override?, :boolean, required: true
  attr :default, :string, required: true

  @doc "Where an account's alerts go with what is chosen now. It keeps its size."
  def alert_routes(assigns) do
    assigns =
      assign(
        assigns,
        :routes,
        AlertChannels.routes(assigns.specific, assigns.override?, assigns.default)
      )

    ~H"""
    <div
      id="alert-routes"
      aria-live="polite"
      class={[
        "h-28 max-sm:h-40 overflow-y-auto p-3 rounded-lg border-2",
        if(@routes == [],
          do: "border-warning bg-warning/20",
          else: "border-base-300 bg-base-200"
        )
      ]}
    >
      <p class="font-bold truncate">Alerts from {@account_name} go to</p>
      <div :for={{name, what} <- @routes} class="grid grid-cols-2 gap-x-4">
        <span class="truncate" title={name}>{name}</span>
        <span>{what}</span>
      </div>
      <div :if={@routes == []} class="flex gap-2">
        <.icon name="hero-exclamation-triangle" class="size-7 shrink-0" />
        <div>
          <p class="font-bold">No channel</p>
          <p>{AlertChannels.fix(@override?, @default)}</p>
        </div>
      </div>
    </div>
    """
  end
end
