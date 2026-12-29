defmodule CloudScheduler.Scheduling.Schedule do
  @moduledoc """
  Starts an instance: again and again at cron times, or once at `start_at`. An
  instance can have several.
  """

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Scheduling,
    data_layer: AshSqlite.DataLayer,
    extensions: [AshJsonApi.Resource]

  alias CloudScheduler.{Clock, Settings}
  alias CloudScheduler.Inventory.ChangeNotifier
  alias CloudScheduler.Scheduling.Occurrence

  @override "Admins can change an instance that someone else has locked, if this is true."

  json_api do
    type "schedule"

    default_fields [
      :kind,
      :cron,
      :start_at,
      :timezone,
      :run_minutes,
      :description,
      :next_start_at,
      :last_edited_by_email
    ]
  end

  sqlite do
    table "schedules"
    repo CloudScheduler.Repo

    references do
      reference :instance, on_delete: :delete
    end

    custom_indexes do
      index [:instance_id]
    end
  end

  actions do
    defaults [:read]

    read :for_instance do
      argument :instance_id, :uuid, allow_nil?: false
      filter expr(instance_id == ^arg(:instance_id))
      prepare build(sort: [id: :asc])
    end

    create :create do
      description """
      Adds a schedule. Give either `cron`, five fields in the time zone `timezone`, or
      `start_at` to start once.
      """

      accept [:cron, :start_at, :timezone, :run_minutes]
      allow_nil_input [:timezone]
      argument :instance_id, :uuid, allow_nil?: false
      notifiers [ChangeNotifier]
      change set_attribute(:instance_id, arg(:instance_id))
      change __MODULE__.LocalZone
      argument :override_lock, :boolean, description: @override
      change __MODULE__.Unlocked
      change __MODULE__.Saved
    end

    update :update do
      accept [:cron, :start_at, :timezone, :run_minutes]
      notifiers [ChangeNotifier]
      require_atomic? false
      argument :override_lock, :boolean, description: @override
      change __MODULE__.Unlocked
      change __MODULE__.Saved
    end

    destroy :destroy do
      primary? true
      notifiers [ChangeNotifier]
      require_atomic? false
      argument :override_lock, :boolean, description: @override
      change __MODULE__.Unlocked
    end

    destroy :expire do
      description "Fails as stale if the schedule was edited or fired since it was read."
      argument :last_fired_for, :utc_datetime_usec, allow_nil?: false
      notifiers [ChangeNotifier]
      require_atomic? false
      change filter(expr(last_fired_for == ^arg(:last_fired_for)))
    end

    update :mark_fired do
      description """
      Records that every time up to `fired_for` has been dealt with. Fails as stale
      if one had been already, or the schedule was edited since.
      """

      accept []
      argument :fired_for, :utc_datetime_usec, allow_nil?: false
      require_atomic? false
      change filter(expr(last_fired_for < ^arg(:fired_for)))
      change set_attribute(:last_fired_for, arg(:fired_for))
    end
  end

  attributes do
    integer_primary_key :id

    attribute :cron, :string, public?: true
    attribute :start_at, :utc_datetime_usec, public?: true

    attribute :timezone, :string do
      allow_nil? false
      public? true
      description "Without one, a new schedule gets the local time zone of its AWS region."
    end

    attribute :run_minutes, :integer do
      allow_nil? false
      public? true
      default &Settings.default_run_minutes/0
      # A year
      constraints min: 1, max: 366 * 24 * 60
    end

    attribute :last_fired_for, :utc_datetime_usec do
      description "Times up to this one are dealt with. Saving sets it to now."
      allow_nil? false
    end
  end

  relationships do
    belongs_to :instance, CloudScheduler.Inventory.Instance,
      allow_nil?: false,
      attribute_public?: true

    belongs_to :last_edited_by, CloudScheduler.Accounts.User
  end

  calculations do
    calculate :last_edited_by_email, :string, expr(last_edited_by.email), public?: true

    calculate :kind, :atom, expr(if is_nil(cron), do: :once, else: :repeating) do
      public? true
      constraints one_of: [:once, :repeating]
    end

    calculate :description, :string, __MODULE__.Description do
      public? true
      description "Such as \"Weekdays, 09:00 to 12:00\", in the schedule's time zone."
    end

    calculate :next_start_at, :utc_datetime_usec, __MODULE__.NextStart do
      public? true
      description "Empty while the instance isn't managed, because nothing starts it then."
    end

    # The end of the scheduled time that is under way now, or nil.
    calculate :under_way_until, :utc_datetime_usec, __MODULE__.UnderWayUntil
  end

  defmodule LocalZone do
    @moduledoc false
    use Ash.Resource.Change

    alias Ash.Changeset
    alias CloudScheduler.Inventory
    alias CloudScheduler.Scheduling.RegionZone

    @impl true
    def change(changeset, _opts, _context) do
      with nil <- Changeset.get_attribute(changeset, :timezone) do
        zone =
          with {:ok, instance} <-
                 Inventory.get_instance(Changeset.get_attribute(changeset, :instance_id)),
               {:ok, zone} <- RegionZone.fetch(instance.region) do
            zone
          else
            _unknown -> Settings.default_timezone()
          end

        Changeset.force_change_attribute(changeset, :timezone, zone)
      else
        _given -> changeset
      end
    end
  end

  defmodule Unlocked do
    @moduledoc "Refuses if someone else has locked the instance."
    use Ash.Resource.Change

    alias Ash.Changeset
    alias CloudScheduler.Scheduling.Lock

    # Done while writing, so that a lock set meanwhile counts.
    @impl true
    def change(changeset, _opts, context) do
      Changeset.before_action(changeset, fn changeset ->
        id = Changeset.get_attribute(changeset, :instance_id)
        override? = Changeset.get_argument(changeset, :override_lock)

        case Lock.check_instance(id, context.actor, override?) do
          :ok -> changeset
          {:error, error} -> Changeset.add_error(changeset, error)
        end
      end)
    end
  end

  defmodule Saved do
    @moduledoc "Checks a schedule, and leaves out every time before now."
    use Ash.Resource.Change

    import Ash.Expr

    alias Ash.Changeset
    alias CloudScheduler.Inventory
    alias CloudScheduler.Scheduling.{Commands, Cron}

    @impl true
    def change(changeset, _opts, context) do
      changeset
      |> only_as_seen()
      |> one_kind()
      |> check_cron()
      |> check_start()
      |> check_timezone()
      |> Changeset.force_change_attribute(:last_edited_by_id, context.actor && context.actor.id)
      |> Changeset.before_action(&skip_the_past/1)
      |> Changeset.before_action(&check_instance/1)
    end

    # Done while writing, so that a tick can't have handled a later time meanwhile.
    defp skip_the_past(changeset),
      do: Changeset.force_change_attribute(changeset, :last_fired_for, Clock.now())

    # Fails as stale if someone else changed it since it was read, because the two
    # changes together could be something that neither of them chose.
    defp only_as_seen(%{action_type: :update, data: seen} = changeset) do
      Enum.reduce([:cron, :start_at, :timezone, :run_minutes], changeset, fn field, changeset ->
        case Map.fetch!(seen, field) do
          nil -> Changeset.filter(changeset, expr(is_nil(^ref(field))))
          value -> Changeset.filter(changeset, expr(^ref(field) == ^value))
        end
      end)
    end

    defp only_as_seen(changeset), do: changeset

    # Giving a saved schedule the other kind of time drops the one it had.
    defp one_kind(changeset) do
      # Not from `attributes`, which leave out what is the same as before.
      params = changeset.params

      given =
        for field <- [:cron, :start_at],
            (params[field] || params[to_string(field)]) != nil,
            do: field

      case {given, changeset.action_type} do
        {[:cron], :update} -> Changeset.force_change_attribute(changeset, :start_at, nil)
        {[:start_at], :update} -> Changeset.force_change_attribute(changeset, :cron, nil)
        _create_or_same_kind -> changeset
      end
      |> require_one_kind()
    end

    defp require_one_kind(changeset) do
      cron = Changeset.get_attribute(changeset, :cron)

      if is_nil(cron) == is_nil(Changeset.get_attribute(changeset, :start_at)),
        do: Changeset.add_error(changeset, field: :cron, message: "or start_at: give either one"),
        else: changeset
    end

    defp check_cron(changeset) do
      with text when is_binary(text) <- Changeset.get_attribute(changeset, :cron),
           result = Cron.parse(text) do
        case result do
          {:ok, cron} ->
            Changeset.force_change_attribute(changeset, :cron, cron.text)

          {:error, message} ->
            Changeset.add_error(changeset, field: :cron, message: message)
        end
      else
        _missing -> changeset
      end
    end

    defp check_start(changeset) do
      start_at = Changeset.get_attribute(changeset, :start_at)
      now = Clock.now()

      cond do
        is_nil(start_at) ->
          changeset

        not DateTime.after?(start_at, now) ->
          Changeset.add_error(changeset,
            field: :start_at,
            message: "has passed. Choose a later time"
          )

        DateTime.after?(start_at, DateTime.shift(now, year: 100)) ->
          Changeset.add_error(changeset, field: :start_at, message: "is too far away")

        true ->
          changeset
      end
    end

    defp check_timezone(changeset) do
      zone = Changeset.get_attribute(changeset, :timezone)

      if is_nil(zone) or match?({:ok, _}, DateTime.now(zone)),
        do: changeset,
        else:
          Changeset.add_error(changeset,
            field: :timezone,
            message: "isn't a time zone. Write it like Europe/London"
          )
    end

    defp check_instance(changeset) do
      with {:ok, instance} <-
             Inventory.get_instance(Changeset.get_attribute(changeset, :instance_id)),
           :ok <- Commands.can_control(instance) do
        changeset
      else
        {:error, error} -> Changeset.add_error(changeset, error)
      end
    end
  end

  defmodule Description do
    @moduledoc false
    use Ash.Resource.Calculation

    @impl true
    def load(_query, _opts, _context), do: [:cron, :start_at, :timezone, :run_minutes]

    @impl true
    def calculate(schedules, _opts, _context) do
      now = Clock.now()
      Enum.map(schedules, &Occurrence.describe(&1, now))
    end
  end

  defmodule NextStart do
    @moduledoc false
    use Ash.Resource.Calculation

    @impl true
    def load(_query, _opts, _context),
      do: [
        :cron,
        :start_at,
        :timezone,
        instance: [:managed, :controllable, :observed_state, account: [:status]]
      ]

    @impl true
    def calculate(schedules, _opts, _context) do
      now = Clock.now()

      Enum.map(schedules, fn schedule ->
        if CloudScheduler.Scheduling.Commands.can_control(schedule.instance) == :ok,
          do: Occurrence.next(schedule, now)
      end)
    end
  end

  defmodule UnderWayUntil do
    @moduledoc false
    use Ash.Resource.Calculation

    @impl true
    def load(_query, _opts, _context), do: [:cron, :start_at, :timezone, :run_minutes]

    @impl true
    def calculate(schedules, _opts, _context) do
      now = Clock.now()

      Enum.map(schedules, fn schedule ->
        with %DateTime{} = start <- Occurrence.latest(schedule, now),
             stop = Occurrence.stop(schedule, start),
             true <- DateTime.after?(stop, now) do
          stop
        else
          _over -> nil
        end
      end)
    end
  end
end
