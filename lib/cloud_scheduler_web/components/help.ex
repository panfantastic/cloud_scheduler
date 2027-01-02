defmodule CloudSchedulerWeb.Help do
  @moduledoc """
  A small "i" beside something that needs explaining, and the box that it opens over the
  page. SPEC.md, section 8.

  Keep it outside a disabled fieldset, or in its legend: it has to work when what it
  explains is switched off.
  """
  use CloudSchedulerWeb, :html

  alias CloudScheduler.Scheduling.Cron

  attr :id, :string, required: true
  attr :about, :string, required: true, doc: "for screen readers, such as \"the lock\""
  attr :title, :string, required: true

  attr :guide, :atom,
    default: nil,
    values: [nil, :lock, :subscribe, :schedule],
    doc: "the pictures that go with the steps, one for each"

  slot :step
  slot :inner_block, doc: "anything after the steps"

  def help(assigns) do
    ~H"""
    <%!-- What the script sets has to stay when the page changes around it. --%>
    <div id={@id} phx-hook=".Help" phx-update="ignore" class="inline-flex shrink-0 align-middle">
      <button
        type="button"
        popovertarget={"#{@id}-box"}
        aria-label={"Help: #{@about}"}
        data-help
        class="relative z-10 grid place-items-center size-7 rounded-full text-primary dark:text-base-content cursor-pointer after:absolute after:-inset-2"
      >
        <.icon name="hero-information-circle" class="size-7" />
      </button>
      <div
        id={"#{@id}-box"}
        popover="auto"
        role="dialog"
        aria-labelledby={"#{@id}-title"}
        class="help-box surface fixed m-0 w-md max-w-[calc(100vw-1rem)] max-h-[calc(100dvh-1rem)] overflow-y-auto p-5 rounded-lg border-2 border-primary text-base text-left font-normal text-base-content shadow-lg"
      >
        <p id={"#{@id}-title"} class="text-lg font-bold">{@title}</p>
        <.guide :if={@guide} name={@guide} />
        <ol :if={@step != []} class="mt-3 space-y-1">
          <li
            :for={{step, number} <- Enum.with_index(@step, 1)}
            data-step={number}
            class="flex gap-3 px-3 py-2 border-l-4 border-transparent rounded-r-lg"
          >
            <span class="font-bold">{number}</span>
            <span>{render_slot(step)}</span>
          </li>
        </ol>
        {render_slot(@inner_block)}
        <div class="flex gap-3 mt-4">
          <button :if={@guide} type="button" data-play class="btn btn-primary w-40">
            Play again
          </button>
          <button type="button" data-close class="btn btn-plain w-28">Close</button>
        </div>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Help">
      const gap = 8
      const each = 3000

      export default {
        mounted() {
          this.opener = this.el.querySelector("[data-help]")
          this.box = this.el.querySelector("[popover]")
          this.play = this.el.querySelector("[data-play]")
          this.steps = this.el.querySelectorAll("[data-step]").length
          this.box.addEventListener("beforetoggle", event => {
            // Where the browser returns the focus to. Not every one focuses a clicked button.
            if (event.newState === "open") this.opener.focus({preventScroll: true})
          })
          this.box.addEventListener("toggle", event => this.toggled(event.newState))
          this.el.querySelector("[data-close]").addEventListener("click", () => this.box.hidePopover())
          this.play?.addEventListener("click", () => this.pressed())
          // What it lies in can close on Escape too, and this comes first.
          this.box.addEventListener("keydown", event => {
            if (event.key === "Escape") event.stopPropagation()
          })
          this.follow = () => this.place()
        },
        destroyed() {
          this.unfollow()
          clearTimeout(this.timer)
        },
        unfollow() {
          window.removeEventListener("scroll", this.follow, true)
          window.removeEventListener("resize", this.follow)
        },
        toggled(state) {
          this.unfollow()
          clearTimeout(this.timer)
          this.timer = null
          if (state !== "open") {
            const now = document.activeElement
            if (!now || now === document.body || this.box.contains(now))
              this.opener.focus({preventScroll: true})
            return
          }
          this.box.scrollTop = 0
          this.place()
          this.el.querySelector("[data-close]").focus({preventScroll: true})
          window.addEventListener("scroll", this.follow, true)
          window.addEventListener("resize", this.follow)
          if (!this.play) return
          if (this.still()) this.show("start", "Show me")
          else this.run()
        },
        still() { return matchMedia("(prefers-reduced-motion: reduce)").matches },
        show(at, words) {
          this.box.dataset.at = at
          this.play.textContent = words
        },
        run(step = 1) {
          const playing = step <= this.steps
          this.show(playing ? step : "end", playing ? "Playing" : "Play again")
          this.play.setAttribute("aria-disabled", playing)
          this.timer = playing ? setTimeout(() => this.run(step + 1), each) : null
        },
        // Without movement, each press shows the next picture.
        pressed() {
          if (this.timer) return
          if (!this.still()) return this.run()
          const next = (+this.box.dataset.at || 0) % this.steps + 1
          this.show(next, next === this.steps ? "Start again" : "Next step")
        },
        // To the left of the side panel, so that what it explains stays in view. Elsewhere
        // below the icon, or above it, or else beside it.
        place() {
          const icon = this.opener.getBoundingClientRect()
          const panel = this.el.closest("aside")?.getBoundingClientRect()
          const {width, height} = this.box.getBoundingClientRect()
          const inside = (at, size, whole) => Math.max(Math.min(at, whole - size - gap), gap)
          const fits = (at, size, whole) => inside(at, size, whole) === at
          const put = (left, top) => {
            this.box.style.left = `${inside(left, width, innerWidth)}px`
            this.box.style.top = `${inside(top, height, innerHeight)}px`
          }
          if (panel && fits(panel.left - gap - width, width, innerWidth))
            return put(panel.left - gap - width, icon.top - 2 * gap)
          const top = [icon.bottom + 2 * gap, icon.top - 2 * gap - height]
            .find(at => fits(at, height, innerHeight))
          if (top !== undefined) return put(icon.left, top)
          const side = [icon.right + 2 * gap, icon.left - 2 * gap - width]
            .find(at => fits(at, width, innerWidth))
          put(side ?? icon.left, icon.top)
        }
      }
    </script>
    """
  end

  @doc "What a cron line means, for someone who has never seen one."
  def cron_help(assigns) do
    ~H"""
    <.help id="help-cron" about="the cron line" title="The cron line">
      <p class="mt-3">
        The app fills this in from the days and the start time. You only need to type one for
        times that those can't give.
      </p>
      <p class="mt-3">It has five parts, in this order. A <b class="font-mono">*</b> means every.</p>
      <ol class="mt-1 pl-7 list-decimal">
        <li>Minute</li>
        <li>Hour, from 0 to 23</li>
        <li>Day of the month</li>
        <li>Month</li>
        <li>Day of the week, where 1 is Monday</li>
      </ol>
      <p class="mt-3">Examples:</p>
      <dl class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 mt-1">
        <dt class="font-mono font-bold whitespace-nowrap">0 9 * * 1-5</dt>
        <dd>Weekdays at 09:00</dd>
        <dt class="font-mono font-bold whitespace-nowrap">0 9 * * 1,3</dt>
        <dd>Mondays and Wednesdays at 09:00</dd>
        <dt class="font-mono font-bold whitespace-nowrap">30 8 1 * *</dt>
        <dd>The 1st of each month at 08:30</dd>
      </dl>
    </.help>
    """
  end

  attr :name, :atom, required: true

  # Drawn from the app's own parts, and shown one step at a time by app.css. The steps say
  # the same, so it is hidden from screen readers, and nothing in it can be pressed.
  defp guide(%{name: name} = assigns) when name in [:lock, :subscribe] do
    assigns =
      assign(
        assigns,
        if(name == :lock,
          do: %{
            off: {"hero-lock-open-solid", "Not locked", "Lock"},
            on: {"hero-lock-closed-solid", "Locked by you", "Unlock"}
          },
          else: %{
            off: {"hero-chat-bubble-left", "Not subscribed", "Subscribe"},
            on: {"hero-chat-bubble-left-solid", "Subscribed", "Unsubscribe"}
          }
        )
      )

    ~H"""
    <div aria-hidden="true" class="guide guide-lock">
      <div class="surface flex items-center gap-3 p-3 rounded-lg border-2 border-base-content/50">
        <span class="guide-swap">
          <span
            data-is="open"
            class="grid place-items-center size-11 rounded-lg border-2 border-base-content/50"
          >
            <.icon name={elem(@off, 0)} class="size-6" />
          </span>
          <span
            data-is="locked"
            class="grid place-items-center size-11 rounded-lg bg-primary text-primary-content"
          >
            <.icon name={elem(@on, 0)} class="size-6" />
          </span>
        </span>
        <b class="guide-swap flex-1">
          <span data-is="open">{elem(@off, 1)}</span><span data-is="locked">{elem(@on, 1)}</span>
        </b>
        <span data-press class="relative btn btn-plain w-34 px-0 pointer-events-none">
          <span class="guide-swap place-items-center">
            <span data-is="open">{elem(@off, 2)}</span><span data-is="locked">{elem(@on, 2)}</span>
          </span>
          <.pointer />
        </span>
      </div>
    </div>
    """
  end

  defp guide(%{name: :schedule} = assigns) do
    assigns = assign(assigns, :days, Enum.with_index(Cron.days()))

    ~H"""
    <div aria-hidden="true" class="guide guide-schedule">
      <div data-part="days" class="grid grid-cols-7 gap-1 p-1">
        <span
          :for={{day, at} <- @days}
          class="grid place-items-center h-10 rounded border-2 border-base-content/50"
          data-on={at < 5}
          style={"--day: #{at}"}
        >
          {day}
        </span>
      </div>
      <div class="flex flex-wrap gap-x-4 gap-y-1 mt-2">
        <div data-part="time" class="p-1">
          <p>Start time</p>
          <p class="surface w-24 px-3 py-1.5 rounded border-2 border-base-content/50">
            <span>09:00</span>
          </p>
        </div>
        <div data-part="length" class="p-1">
          <p>Stays on</p>
          <p class="surface w-28 px-3 py-1.5 rounded border-2 border-base-content/50">
            <span>3 hours</span>
          </p>
        </div>
      </div>
      <p data-part="words" class="mt-2 px-1 font-bold"><span>Weekdays, 09:00 to 12:00</span></p>
    </div>
    """
  end

  defp pointer(assigns) do
    ~H"""
    <svg data-pointer viewBox="0 0 24 24" class="absolute size-7 left-1/2 top-1/2">
      <path
        d="M4 2v17l4.6-4.2 3 7 2.9-1.3-3-6.8H18z"
        class="fill-base-content stroke-base-100"
        stroke-width="1.5"
      />
    </svg>
    """
  end
end
