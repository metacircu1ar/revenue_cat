defmodule RevenueCat.Ecto.WebhookEventTest do
  use ExUnit.Case, async: true

  defmodule Event do
    use Ecto.Schema

    schema "revenuecat_webhook_events" do
      field(:external_id, :string)
      field(:event_type, :string)
      field(:app_user_id, :string)
      field(:payload, :map)
      field(:processed_at, :utc_datetime)
      field(:sync_failed_at, :utc_datetime)
      field(:sync_error, :string)
      field(:last_sync_attempt_at, :utc_datetime)
      field(:sync_attempt_count, :integer)
    end
  end

  describe "create_changeset/2" do
    test "validates required fields" do
      changeset = RevenueCat.Ecto.WebhookEvent.create_changeset(%Event{}, %{})

      refute changeset.valid?
      assert errors_on(changeset)[:external_id] == ["can't be blank"]
      assert errors_on(changeset)[:payload] == ["can't be blank"]
    end

    test "enforces external_id max length" do
      attrs = %{
        "external_id" => String.duplicate("a", 256),
        "payload" => %{"event" => %{"id" => "evt_1"}}
      }

      changeset = RevenueCat.Ecto.WebhookEvent.create_changeset(%Event{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset)[:external_id] == ["should be at most 255 character(s)"]
    end

    test "accepts valid attrs including optional fields" do
      attrs = %{
        "external_id" => "evt_1",
        "event_type" => "INITIAL_PURCHASE",
        "app_user_id" => "user_123",
        "payload" => %{"event" => %{"id" => "evt_1"}}
      }

      changeset = RevenueCat.Ecto.WebhookEvent.create_changeset(%Event{}, attrs)

      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :external_id) == "evt_1"
      assert Ecto.Changeset.get_field(changeset, :event_type) == "INITIAL_PURCHASE"
      assert Ecto.Changeset.get_field(changeset, :app_user_id) == "user_123"
    end

    test "adds expected unique constraint metadata" do
      attrs = %{"external_id" => "evt_1", "payload" => %{}}

      changeset = RevenueCat.Ecto.WebhookEvent.create_changeset(%Event{}, attrs)

      assert [constraint] = changeset.constraints
      assert constraint.type == :unique
      assert constraint.constraint == "revenuecat_webhook_events_external_id_idx"
      assert constraint.field == :external_id
    end

    test "supports custom external_id constraint name" do
      attrs = %{"external_id" => "evt_1", "payload" => %{}}

      changeset =
        RevenueCat.Ecto.WebhookEvent.create_changeset(%Event{}, attrs,
          external_id_constraint_name: "revenuecat_webhook_events_external_id_index"
        )

      assert [constraint] = changeset.constraints
      assert constraint.type == :unique
      assert constraint.constraint == "revenuecat_webhook_events_external_id_index"
      assert constraint.field == :external_id
    end

    test "normalizes atom constraint names to strings" do
      attrs = %{"external_id" => "evt_1", "payload" => %{}}

      changeset =
        RevenueCat.Ecto.WebhookEvent.create_changeset(%Event{}, attrs,
          external_id_constraint_name: :revenuecat_webhook_events_external_id_index
        )

      assert [constraint] = changeset.constraints
      assert constraint.constraint == "revenuecat_webhook_events_external_id_index"
    end
  end

  describe "changeset/2" do
    test "is a backward-compatible alias for create_changeset/2" do
      attrs = %{"external_id" => "evt_alias", "payload" => %{}}

      direct = RevenueCat.Ecto.WebhookEvent.create_changeset(%Event{}, attrs)
      alias_changeset = RevenueCat.Ecto.WebhookEvent.changeset(%Event{}, attrs)

      assert direct.valid? == alias_changeset.valid?
      assert direct.changes == alias_changeset.changes
      assert direct.errors == alias_changeset.errors
    end
  end

  describe "synced_changeset/2" do
    test "requires processed_at, last_sync_attempt_at, and sync_attempt_count" do
      changeset = RevenueCat.Ecto.WebhookEvent.synced_changeset(%Event{}, %{})

      refute changeset.valid?
      assert errors_on(changeset)[:processed_at] == ["can't be blank"]
      assert errors_on(changeset)[:last_sync_attempt_at] == ["can't be blank"]
      assert errors_on(changeset)[:sync_attempt_count] == ["can't be blank"]
    end

    test "accepts valid attrs and allows clearing failure fields" do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      attrs = %{
        "processed_at" => now,
        "sync_failed_at" => nil,
        "sync_error" => nil,
        "last_sync_attempt_at" => now,
        "sync_attempt_count" => 2
      }

      changeset = RevenueCat.Ecto.WebhookEvent.synced_changeset(%Event{}, attrs)

      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :processed_at) == now
      assert Ecto.Changeset.get_field(changeset, :last_sync_attempt_at) == now
      assert Ecto.Changeset.get_field(changeset, :sync_attempt_count) == 2
      assert Ecto.Changeset.get_field(changeset, :sync_failed_at) == nil
      assert Ecto.Changeset.get_field(changeset, :sync_error) == nil
    end
  end

  describe "failed_changeset/2" do
    test "requires failure tracking fields" do
      changeset = RevenueCat.Ecto.WebhookEvent.failed_changeset(%Event{}, %{})

      refute changeset.valid?
      assert errors_on(changeset)[:sync_failed_at] == ["can't be blank"]
      assert errors_on(changeset)[:sync_error] == ["can't be blank"]
      assert errors_on(changeset)[:last_sync_attempt_at] == ["can't be blank"]
      assert errors_on(changeset)[:sync_attempt_count] == ["can't be blank"]
    end

    test "enforces sync_error max length" do
      attrs = %{
        "sync_failed_at" => DateTime.utc_now(),
        "sync_error" => String.duplicate("x", 1001),
        "last_sync_attempt_at" => DateTime.utc_now(),
        "sync_attempt_count" => 1
      }

      changeset = RevenueCat.Ecto.WebhookEvent.failed_changeset(%Event{}, attrs)

      refute changeset.valid?
      assert errors_on(changeset)[:sync_error] == ["should be at most 1000 character(s)"]
    end

    test "accepts valid attrs" do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      attrs = %{
        "sync_failed_at" => now,
        "sync_error" => "timeout",
        "last_sync_attempt_at" => now,
        "sync_attempt_count" => 3
      }

      changeset = RevenueCat.Ecto.WebhookEvent.failed_changeset(%Event{}, attrs)

      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :sync_failed_at) == now
      assert Ecto.Changeset.get_field(changeset, :sync_error) == "timeout"
      assert Ecto.Changeset.get_field(changeset, :last_sync_attempt_at) == now
      assert Ecto.Changeset.get_field(changeset, :sync_attempt_count) == 3
    end
  end

  defp errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
