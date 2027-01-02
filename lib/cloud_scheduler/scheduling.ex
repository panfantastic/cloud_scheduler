defmodule CloudScheduler.Scheduling do
  @moduledoc """
  The runs, when each instance is on and until when, and the schedules that start
  them.

  What users do comes in through the generic actions on `Run`. What happens in the
  cloud comes in through `CloudScheduler.Scheduling.Reconciler`.
  """

  use Ash.Domain, otp_app: :cloud_scheduler, extensions: [AshJsonApi.Domain]

  alias CloudScheduler.Scheduling.{PersonalAlert, Run, Schedule, Subscriptions}

  json_api do
    routes do
      base_route "/instances", Run do
        index :api_for_instance, route: "/:instance_id/runs"
        post :start, route: "/:instance_id/start"
        post :set_stop_time, route: "/:instance_id/stop-time"
        post :extend, route: "/:instance_id/extend"
        post :follow_schedule, route: "/:instance_id/follow-schedule"
        post :stop, route: "/:instance_id/stop"
      end

      base_route "/instances", Schedule do
        index :for_instance, route: "/:instance_id/schedules"
        post :create, route: "/:instance_id/schedules"
      end

      base_route "/schedules", Schedule do
        get :read
        patch :update
        delete :destroy, query_params: [:override_lock]
      end
    end
  end

  resources do
    resource Schedule do
      define :create_schedule, action: :create
      define :update_schedule, action: :update
      define :delete_schedule, action: :destroy
      define :get_schedule, action: :read, get_by: [:id]
      define :list_schedules, action: :for_instance, args: [:instance_id]
      define :list_all_schedules, action: :read
      define :mark_fired, args: [:fired_for]
      define :expire_schedule, action: :expire, args: [:last_fired_for]
    end

    resource Run do
      define :start_run, action: :start, args: [:instance_id]
      define :set_stop_time, args: [:instance_id]
      define :extend_run, action: :extend, args: [:instance_id, :minutes]
      define :follow_schedule, args: [:instance_id]
      define :stop_run, action: :stop, args: [:instance_id]
      define :list_runs, action: :for_instance, args: [:instance_id]
      define :get_run, action: :read, get_by: [:id]

      define :get_open_run,
        action: :open,
        args: [:instance_id],
        get?: true,
        not_found_error?: false

      define :list_open_runs_in_account, action: :open_in_account, args: [:account_id]
      define :list_due_runs, action: :due, args: [:now]

      define :next_run_to_stop,
        action: :next_to_stop,
        args: [:now],
        get?: true,
        not_found_error?: false

      define :list_runs_to_warn, action: :to_warn, args: [:now, :until]
      define :list_late_runs, action: :late, args: [:since]
      define :record_warning, args: [:seen_stop_at]
      define :create_run, action: :create
      define :begin_due_stop, args: [:now]
      define :update_run, action: :update
    end

    resource PersonalAlert do
      define :record_personal_alert, action: :record
      define :keep_for_late, args: [:run_id, :user_id, :late_as]
    end
  end

  defdelegate forget_untold(instance_id, user_id), to: Subscriptions
end
