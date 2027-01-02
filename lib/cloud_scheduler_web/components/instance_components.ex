defmodule CloudSchedulerWeb.InstanceComponents do
  @moduledoc "What the instance list and the page of one instance both show."
  use CloudSchedulerWeb, :html

  alias CloudScheduler.Accounts.User
  alias CloudScheduler.Inventory.{PowerState, Rules}
  alias CloudScheduler.Scheduling.{Commands, Lock}
  alias CloudScheduler.Settings
  alias CloudSchedulerWeb.Times

  @doc "What the list and the controls need to know about an instance."
  def details do
    [
      account: [:region_statuses],
      locked_by: [],
      subscriptions: [],
      open_run: [:power_actions, :personal_alerts],
      schedules: [:description, :next_start_at, :under_way_until, :last_edited_by_email]
    ]
  end

  @doc "A reminder that nothing is really started or stopped, while that is so."
  def dry_run_note(assigns) do
    ~H"""
    <p :if={!Settings.power_actions_live?()} id="dry-run" class="alert alert-info">
      Dry run: starts and stops are only written to the log. Nothing is sent to AWS.
    </p>
    """
  end

  attr :instance, :map, required: true
  attr :mark?, :boolean, default: true, doc: "whether to say here that AWS can't be read"

  def state(assigns) do
    assigns = assign(assigns, :state, PowerState.shown(assigns.instance))

    ~H"""
    <span data-role="state" class="flex items-center gap-2">
      <span class={[
        "size-3 shrink-0 rounded-full",
        case @state do
          :running -> "bg-success"
          state when state in [:pending, :stopping, :shutting_down] -> "bg-warning"
          _ -> "border-2 border-base-content/70"
        end
      ]} />
      {state_word(@state)}
      <span
        :if={@instance.power_error}
        data-role="power-error"
        role="img"
        aria-label={@instance.power_error}
        title={@instance.power_error}
        class="text-error"
      >
        <.icon name="hero-exclamation-circle" class="size-5" />
      </span>
      <.unreachable :if={@mark? and unreachable?(@instance)} />
    </span>
    """
  end

  def unreachable(assigns) do
    ~H"""
    <span
      data-role="unreachable"
      role="img"
      aria-label="Can't reach AWS, state is out of date, contact support"
      title="Can't reach AWS, state is out of date, contact support"
      class="text-amber-700 dark:text-amber-300"
    >
      <.icon name="hero-exclamation-triangle" class="size-5" />
    </span>
    """
  end

  @doc "Whether the last try to read the instance's region failed."
  def unreachable?(%{account: account, region: region}),
    do:
      account.status == :on and
        Enum.any?(account.region_statuses, &(&1.region == region and &1.last_error != nil))

  defp state_word(:pending), do: "Starting"

  defp state_word(state),
    do: state |> to_string() |> String.replace("_", " ") |> String.capitalize()

  @doc "When the open run stops, or that the last start failed. Nothing otherwise."
  attr :instance, :map, required: true
  attr :now, DateTime, required: true
  attr :timezone, :string, required: true

  def stop(assigns) do
    ~H"""
    <%= case @instance.open_run do %>
      <% nil -> %>
        <span :if={@instance.power_error} class="text-error">Start failed</span>
      <% run -> %>
        <span data-role="stop">
          <%= cond do %>
            <% run.status == :stopping and not PowerState.accepted?(run, :stop) -> %>
              Stop is due
            <% run.status == :stopping -> %>
              Stop sent
            <% run.status == :stop_failed -> %>
              <span class="text-error">Stop failed</span>
            <% run.stop_mode == :indefinite -> %>
              <.no_stop_time />
            <% not DateTime.after?(run.stop_at, @now) -> %>
              Stop is due
            <% true -> %>
              Stops {Times.phrase(run.stop_at, @now, @timezone)}
          <% end %>
        </span>
    <% end %>
    """
  end

  def no_stop_time(assigns) do
    ~H|<span class="text-xl leading-none">∞</span> No stop time|
  end

  attr :instance, :map, required: true

  @doc "Its type, to go after its name. Nothing if AWS hasn't been asked for it yet."
  def instance_type(assigns) do
    ~H"""
    <span
      :if={@instance.instance_type}
      data-role="type"
      class="text-base-content/70 whitespace-nowrap"
    >
      {@instance.instance_type}
    </span>
    """
  end

  @doc "The key of the tag that silences an instance, or nil if nothing could be silenced."
  def silence_key, do: Settings.slack_bot_token() && Settings.silence_tag_key()

  attr :instance, :map, required: true
  attr :silence_key, :string, required: true, doc: "see `silence_key/0`"

  @doc """
  A bell with a line through it, if the instance's tag keeps its alerts out of the
  channels. Its room is always there, so that nothing moves when the tag comes or goes.
  """
  def silenced(%{instance: instance, silence_key: key} = assigns) do
    silenced? = key != nil and Rules.silenced?(instance.tags)
    words = if silenced?, do: "Channel alerts are silenced by its tag"
    assigns = assign(assigns, :words, words)

    ~H"""
    <span
      data-role={@words && "silenced"}
      role={@words && "img"}
      aria-label={@words}
      title={@words}
      class={["inline-flex items-center w-5 h-[1lh] shrink-0", !@words && "invisible"]}
    >
      <.icon name="hero-bell-slash-solid" class="size-5" />
    </span>
    """
  end

  @doc "What the instance's lock means for this user. See `CloudScheduler.Scheduling.Lock`."
  def lock(instance, user), do: Lock.verdict(instance, user)

  attr :instance, :map, required: true
  attr :user, :map, required: true

  @doc "Who has locked it, as a label for the list. Nothing if nobody has."
  def lock_label(assigns) do
    assigns = assign(assigns, :lock, lock(assigns.instance, assigns.user))

    ~H"""
    <span
      :if={@lock != :open}
      data-role="lock"
      title={lock_title(@lock)}
      class={[
        "inline-flex items-center gap-1.5 max-w-full h-9 px-2 rounded-lg border-2 font-bold",
        if(match?({:own, _}, @lock),
          do: "border-primary bg-primary text-primary-content",
          else: "border-base-content/50"
        )
      ]}
    >
      <.icon name="hero-lock-closed-solid" class="size-5 shrink-0" />
      <span class="sr-only">{lock_title(@lock)}</span>
      <span class="truncate" aria-hidden="true">{lock_name(@lock)}</span>
    </span>
    """
  end

  @doc "A sentence for the questions that an admin gets about someone else's lock, or nil."
  def lock_warning({:admin, holder}), do: "#{holder.email} has locked this instance. "
  def lock_warning(_lock), do: nil

  @doc "The same as a heading."
  def lock_title({:own, _user}), do: "Locked by you"
  def lock_title({_whose, holder}), do: "Locked by #{holder.email}"

  defp lock_name({:own, _user}), do: "You"

  defp lock_name({_whose, %{email: email}}), do: User.name(email)

  @doc "Whether the instance gets any controls."
  def controls?(instance), do: Commands.can_control(instance) == :ok

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :string, required: true
  attr :rest, :global

  @doc """
  A 24-hour time, typed or scrolled to. Not the browser's own time field, which shows AM
  and PM in some languages. The picker opens over the page, and only fills the box.
  """
  def time_field(assigns) do
    ~H"""
    <div id={"#{@id}-field"} phx-hook=".TimePicker" class="flex w-fit">
      <input
        id={@id}
        type="text"
        name={@name}
        value={@value}
        phx-debounce="300"
        autocomplete="off"
        spellcheck="false"
        class="input w-24 rounded-r-none"
        {@rest}
      />
      <button
        id={"#{@id}-open"}
        type="button"
        popovertarget={"#{@id}-picker"}
        aria-label="Choose a time"
        class="btn btn-plain btn-square -ml-0.5 rounded-l-none"
      >
        <.icon name="hero-clock" class="size-5" />
      </button>
      <div
        id={"#{@id}-picker"}
        popover="auto"
        role="dialog"
        aria-label="Choose a time"
        phx-update="ignore"
        class="time-picker surface fixed m-0 p-3 rounded-lg border-2 border-primary text-base-content shadow-lg"
      >
        <div class="flex gap-3">
          <.time_column part="hour" label="Hour" count={24} />
          <.time_column part="minute" label="Minute" count={60} />
        </div>
        <button type="button" data-done class="btn btn-plain w-full mt-3">Done</button>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".TimePicker">
      const gap = 8
      const two = number => String(number).padStart(2, "0")

      export default {
        mounted() {
          this.input = this.el.querySelector("input")
          this.opener = this.el.querySelector("[popovertarget]")
          this.picker = this.el.querySelector("[popover]")
          this.columns = [...this.picker.querySelectorAll("[data-part]")]
          this.columns.forEach(column => this.listen(column))
          this.picker.addEventListener("beforetoggle", event => {
            if (event.newState !== "open") return
            // Where the browser returns the focus to. Not every one focuses a clicked button.
            this.opener.focus({preventScroll: true})
            this.read()
          })
          this.picker.addEventListener("toggle", event => this.toggled(event.newState))
          this.picker.querySelector("[data-done]").addEventListener("click", () => this.picker.hidePopover())
          this.follow = () => this.place()
        },
        destroyed() { this.unfollow() },
        unfollow() {
          window.removeEventListener("scroll", this.follow, true)
          window.removeEventListener("resize", this.follow)
        },
        // The same ways to write a time that the app understands.
        read() {
          const parts = this.input.value.trim().match(/^(?:(\d{1,2})[:.](\d\d)|(\d\d)(\d\d))$/)
          const [hour, minute] = parts ? [+(parts[1] || parts[3]), +(parts[2] || parts[4])] : [12, 0]
          this.time = hour < 24 && minute < 60 ? {hour, minute} : {hour: 12, minute: 0}
          this.columns.forEach(column => this.draw(column))
        },
        draw(column) {
          const value = this.time[column.dataset.part]
          const count = +column.dataset.count
          column.setAttribute("aria-valuenow", value)
          column.setAttribute("aria-valuetext", two(value))
          column.querySelectorAll("[data-row]").forEach((el, i) => {
            el.textContent = two((value + i - 2 + count) % count)
          })
        },
        // Going round, and without touching the other column.
        turn(column, steps) {
          // Someone else has just locked the instance.
          if (this.input.matches(":disabled")) return this.picker.hidePopover()
          const {part, count} = column.dataset
          this.time[part] = (this.time[part] + steps + +count) % +count
          this.draw(column)
          this.input.value = `${two(this.time.hour)}:${two(this.time.minute)}`
          this.input.dispatchEvent(new Event("input", {bubbles: true}))
          // So that the page hears of it now, and not when typing would be over.
          this.input.dispatchEvent(new Event("blur"))
        },
        listen(column) {
          const rows = [...column.querySelectorAll("[data-row]")]
          const height = () => rows[2].offsetHeight
          let wheeled = 0
          column.addEventListener("wheel", event => {
            event.preventDefault()
            // A notch is one event of 40 pixels or more. A touchpad sends many small ones.
            wheeled += event.deltaMode === 1 ? event.deltaY * 16 : event.deltaY
            if (Math.abs(wheeled) < 40) return
            this.turn(column, Math.sign(wheeled))
            wheeled = 0
          }, {passive: false})

          let from = null
          let dragged = false
          column.addEventListener("pointerdown", event => {
            if (event.button !== 0) return
            column.setPointerCapture(event.pointerId)
            from = event.clientY
            dragged = false
          })
          column.addEventListener("pointermove", event => {
            if (from === null) return
            const moved = from - event.clientY
            // A hand is never quite still when it clicks.
            if (Math.abs(moved) > 5) dragged = true
            const steps = Math.trunc(moved / height())
            if (steps === 0) return
            from -= steps * height()
            this.turn(column, steps)
          })
          column.addEventListener("pointerup", event => {
            if (from !== null && !dragged) {
              const picked = rows.findIndex(row => {
                const {top, bottom} = row.getBoundingClientRect()
                return event.clientY >= top && event.clientY < bottom
              })
              if (picked !== -1) this.turn(column, picked - 2)
            }
            from = null
          })
          column.addEventListener("pointercancel", () => { from = null })

          column.addEventListener("keydown", event => {
            const steps = {ArrowUp: -1, ArrowDown: 1}[event.key]
            if (steps) this.turn(column, steps)
            else if (event.key === "Enter") this.picker.hidePopover()
            else return
            event.preventDefault()
          })
        },
        toggled(state) {
          this.unfollow()
          if (state !== "open") {
            const now = document.activeElement
            if (!now || now === document.body || this.picker.contains(now)) this.opener.focus()
            return
          }
          this.place()
          this.columns[0].focus({preventScroll: true})
          window.addEventListener("scroll", this.follow, true)
          window.addEventListener("resize", this.follow)
        },
        // Below the box, or above it, or else beside it, so that the box stays in view.
        place() {
          this.picker.classList.remove("short")
          if (this.settle()) return
          this.picker.classList.add("short")
          this.settle()
        },
        settle() {
          const box = this.el.getBoundingClientRect()
          const {width, height} = this.picker.getBoundingClientRect()
          const [below, above] = [box.bottom + gap, box.top - gap - height]
          const [right, left] = [box.right + gap, box.left - gap - width]
          const inside = (at, size, whole) => Math.max(Math.min(at, whole - size - gap), gap)
          const fits = (at, size, whole) => inside(at, size, whole) === at
          const top = [below, above].find(at => fits(at, height, innerHeight))
          const side = [right, left].find(at => fits(at, width, innerWidth))
          this.picker.style.top = `${top ?? inside(box.top, height, innerHeight)}px`
          this.picker.style.left =
            `${top === undefined && side !== undefined ? side : inside(box.left, width, innerWidth)}px`
          return top !== undefined || side !== undefined
        }
      }
    </script>
    """
  end

  attr :part, :string, required: true
  attr :label, :string, required: true
  attr :count, :integer, required: true

  # Five values, with the chosen one always in the middle.
  defp time_column(assigns) do
    ~H"""
    <div class="text-center">
      <p class="mb-1 font-bold" aria-hidden="true">{@label}</p>
      <div
        role="spinbutton"
        tabindex="0"
        aria-label={@label}
        aria-valuemin="0"
        aria-valuemax={@count - 1}
        data-part={@part}
        data-count={@count}
        class="w-20 rounded-lg border-2 border-base-content/50 overflow-hidden cursor-pointer select-none touch-none"
      >
        <div
          :for={row <- 0..4}
          data-row
          aria-hidden="true"
          class={[
            "h-10 leading-10",
            if(row == 2,
              do: "bg-primary text-primary-content font-bold",
              else: "text-base-content/70"
            )
          ]}
        >
        </div>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :minutes, :integer, required: true
  attr :target, :any, required: true
  attr :unit, :string, default: "hours"

  @doc """
  A length with a button on each side, which send `fewer_hours` and `more_hours`. Less than
  nothing is time to take off, which the words next to it say.
  """
  def length_stepper(assigns) do
    ~H"""
    <button
      id={"#{@id}-fewer"}
      type="button"
      phx-click="fewer_hours"
      phx-target={@target}
      aria-label={"Fewer #{@unit}"}
      class="btn btn-plain btn-square text-xl"
    >
      −
    </button>
    <span aria-live="polite" class="w-24 text-center font-bold">
      <span :if={@minutes < 0} class="sr-only">Subtract</span>
      {if @minutes == 0, do: "0 #{@unit}", else: Times.length_words(abs(@minutes))}
    </span>
    <button
      id={"#{@id}-more"}
      type="button"
      phx-click="more_hours"
      phx-target={@target}
      aria-label={"More #{@unit}"}
      class="btn btn-plain btn-square text-xl"
    >
      +
    </button>
    """
  end

  @doc "When any of its schedules next starts the instance, or nil."
  def next_start(instance) do
    instance.schedules
    |> Enum.map(& &1.next_start_at)
    |> Enum.reject(&is_nil/1)
    |> Enum.min(DateTime, fn -> nil end)
  end

  @doc "The instance's schedules, on one line."
  attr :instance, :map, required: true
  attr :now, DateTime, required: true
  attr :timezone, :string, required: true

  def schedule_line(assigns) do
    ~H"""
    <%= case @instance.schedules do %>
      <% [] -> %>
        No schedule
      <% [%{cron: nil} = schedule] -> %>
        <span data-role="schedule">
          Scheduled once: {Times.phrase(schedule.start_at, @now, @timezone)}
        </span>
      <% [schedule] -> %>
        <span data-role="schedule">Scheduled: {within_sentence(schedule.description)}{zone_words(
          schedule,
          @timezone
        )}</span>
      <% several -> %>
        <span data-role="schedule">{length(several)} schedules{next_words(assigns)}</span>
    <% end %>
    """
  end

  defp next_words(assigns) do
    if next = next_start(assigns.instance),
      do: ", next #{Times.phrase(next, assigns.now, assigns.timezone)}"
  end

  # Schedules are in their own time zone, and everything else is in the viewer's.
  defp zone_words(%{timezone: zone}, zone), do: nil
  defp zone_words(%{timezone: zone}, _viewer), do: ", #{zone} time"

  @doc "A description inside a sentence. Names of days keep their capital."
  def within_sentence(<<first::binary-size(1), rest::binary>> = text) do
    if String.starts_with?(text, ["Every", "Week", "At "]),
      do: String.downcase(first) <> rest,
      else: text
  end

  # One that is on now, and starts no more, comes first.
  defp soonest_first(schedules) do
    {coming, on_now} = Enum.split_with(schedules, & &1.next_start_at)
    on_now ++ Enum.sort_by(coming, & &1.next_start_at, DateTime)
  end

  @doc "All there is to know about the instance's schedules, with links to change them."
  attr :instance, :map, required: true
  attr :now, DateTime, required: true
  attr :timezone, :string, required: true
  attr :address, :any, required: true, doc: "gives the address that shows the editor for an ID"
  attr :shut?, :boolean, required: true, doc: "whether someone else's lock keeps this user out"

  def schedule_details(assigns) do
    ~H"""
    <div class="divide-y divide-base-content/25 border-y border-base-content/25">
      <p :if={@instance.schedules == []} class="py-4">It starts only when someone starts it.</p>
      <p :if={@instance.schedules != [] and not controls?(@instance)} class="py-4">
        This doesn't start anything now, because the scheduler can't start this instance.
      </p>
      <div
        :for={schedule <- soonest_first(@instance.schedules)}
        data-schedule={schedule.id}
        class="flex items-start justify-between gap-4 py-4"
      >
        <div>
          <h3 class="font-bold">{if schedule.cron, do: "Repeating", else: "Once"}</h3>
          <dl class="grid grid-cols-[7rem_1fr] gap-x-4 gap-y-1">
            <dt class="text-base-content/70">Runs</dt>
            <dd>{schedule.description}</dd>
            <%= if schedule.cron do %>
              <dt class="text-base-content/70">Next start</dt>
              <dd>
                {if schedule.next_start_at,
                  do: Times.capitalize(Times.phrase(schedule.next_start_at, @now, @timezone)),
                  else: "Never"}
              </dd>
            <% end %>
            <dt class="text-base-content/70">Time zone</dt>
            <dd>{schedule.timezone}</dd>
            <%= if schedule.cron do %>
              <dt class="text-base-content/70">Cron</dt>
              <dd class="font-mono">{schedule.cron}</dd>
            <% end %>
            <%= if schedule.last_edited_by_email do %>
              <dt class="text-base-content/70">Changed by</dt>
              <dd class="wrap-anywhere">{schedule.last_edited_by_email}</dd>
            <% end %>
          </dl>
        </div>
        <.link
          :if={!@shut?}
          id={"edit-schedule-#{schedule.id}"}
          patch={@address.(schedule.id)}
          class="btn btn-plain settle"
        >
          Edit <span class="sr-only">schedule: {schedule.description}</span>
        </.link>
      </div>
    </div>
    """
  end

  @doc """
  Opens the schedules in their modal, or straight away the editor if there are none yet.
  Someone whom a lock keeps out can only look.
  """
  attr :instance, :map, required: true
  attr :address, :any, required: true
  attr :shut?, :boolean, default: false

  def schedules_button(assigns) do
    ~H"""
    <button
      :if={@shut? and @instance.schedules == []}
      id="edit-schedules"
      type="button"
      disabled
      class="btn btn-plain"
    >
      Add a schedule
    </button>
    <.link
      :if={not @shut? or @instance.schedules != []}
      id="edit-schedules"
      patch={@address.(if @instance.schedules == [], do: "new", else: "list")}
      class="btn btn-plain"
    >
      <%= cond do %>
        <% @instance.schedules == [] -> %>
          Add a schedule
        <% @shut? -> %>
          View <span class="sr-only">the schedules</span>
        <% true -> %>
          Edit <span class="sr-only">the schedules</span>
      <% end %>
    </.link>
    """
  end

  @doc "The instance's schedules in a line of their own."
  def schedules_words(%{schedules: []}, _now, _viewer), do: "No schedule"

  def schedules_words(%{schedules: [schedule]}, _now, viewer) do
    once = if schedule.cron, do: "", else: "Once: "
    "#{once}#{schedule.description}#{zone_words(schedule, viewer)}"
  end

  def schedules_words(%{schedules: several} = instance, now, viewer) do
    "#{length(several)} schedules#{next_words(%{instance: instance, now: now, timezone: viewer})}"
  end

  attr :instance, :map, required: true
  attr :tag_key, :string, required: true

  def unmanaged(assigns) do
    ~H"""
    <span :if={!@instance.managed} data-role="unmanaged">
      Not managed: {unmanaged_reason(@instance.tags[@tag_key], @tag_key)}
    </span>
    """
  end

  defp unmanaged_reason(nil, _key), do: "no tag"
  defp unmanaged_reason("", key), do: "#{key} is empty"
  defp unmanaged_reason(value, key), do: "#{key} is #{value}"
end
