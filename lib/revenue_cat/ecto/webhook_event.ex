if Code.ensure_loaded?(Ecto.Changeset) do
  defmodule RevenueCat.Ecto.WebhookEvent do
    @moduledoc """
    Reusable Ecto changesets for RevenueCat webhook ingestion tables.

    This module requires `:ecto` to be available.
    """

    import Ecto.Changeset

    @default_external_id_constraint_name "revenuecat_webhook_events_external_id_idx"

    @doc """
    Creates a changeset for inserting a webhook event.
    """
    def create_changeset(event, attrs), do: create_changeset(event, attrs, [])

    @doc """
    Creates a changeset for inserting a webhook event with configurable unique constraint name.

    Options:

    - `:external_id_constraint_name` (string or atom)
    """
    def create_changeset(event, attrs, opts) when is_list(opts) do
      external_id_constraint_name =
        opts
        |> Keyword.get(:external_id_constraint_name, @default_external_id_constraint_name)
        |> normalize_constraint_name(@default_external_id_constraint_name)

      event
      |> cast(attrs, [:external_id, :event_type, :app_user_id, :payload])
      |> validate_required([:external_id, :payload])
      |> validate_length(:external_id, max: 255)
      |> unique_constraint(:external_id, name: external_id_constraint_name)
    end

    @doc """
    Backward-compatible alias for create_changeset/2.
    """
    def changeset(event, attrs), do: create_changeset(event, attrs)

    defp normalize_constraint_name(value, _default)
         when is_atom(value) and value != nil do
      Atom.to_string(value)
    end

    defp normalize_constraint_name(value, default) when is_binary(value) do
      case String.trim(value) do
        "" -> default
        trimmed -> trimmed
      end
    end

    defp normalize_constraint_name(_value, default), do: default

    @doc """
    Creates a changeset for marking an event sync as successful.
    """
    def synced_changeset(event, attrs) do
      event
      |> cast(attrs, [
        :processed_at,
        :sync_failed_at,
        :sync_error,
        :last_sync_attempt_at,
        :sync_attempt_count
      ])
      |> validate_required([:processed_at, :last_sync_attempt_at, :sync_attempt_count])
    end

    @doc """
    Creates a changeset for marking an event sync as failed.
    """
    def failed_changeset(event, attrs) do
      event
      |> cast(attrs, [:sync_failed_at, :sync_error, :last_sync_attempt_at, :sync_attempt_count])
      |> validate_required([
        :sync_failed_at,
        :sync_error,
        :last_sync_attempt_at,
        :sync_attempt_count
      ])
      |> validate_length(:sync_error, max: 1000)
    end
  end
else
  defmodule RevenueCat.Ecto.WebhookEvent do
    @moduledoc """
    Optional Ecto integration for webhook-event changesets.

    Ecto is not available in the current build.
    """

    @ecto_unavailable_message "RevenueCat.Ecto.WebhookEvent requires :ecto. Add {:ecto, \"~> 3.13\"} to your deps."

    @doc false
    def create_changeset(_event, _attrs), do: raise(RuntimeError, @ecto_unavailable_message)

    @doc false
    def create_changeset(_event, _attrs, _opts),
      do: raise(RuntimeError, @ecto_unavailable_message)

    @doc false
    def changeset(_event, _attrs), do: raise(RuntimeError, @ecto_unavailable_message)

    @doc false
    def synced_changeset(_event, _attrs), do: raise(RuntimeError, @ecto_unavailable_message)

    @doc false
    def failed_changeset(_event, _attrs), do: raise(RuntimeError, @ecto_unavailable_message)
  end
end
