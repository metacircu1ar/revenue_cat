defmodule RevenueCat.WebhookPostgresIntegrationTest do
  @moduledoc """
  Postgres-backed integration coverage for `RevenueCat.Webhook` exactly-once semantics.

  These tests are intentionally opt-in:
  set `REVENUE_CAT_TEST_DATABASE_URL` (or `DATABASE_URL`) and run with `--include integration`.
  """

  use ExUnit.Case, async: false

  @moduletag :integration

  @table "revenuecat_webhook_events_integration"
  @external_id_constraint_name "revenuecat_webhook_events_integration_external_id_idx"

  defmodule TestRepo do
    use Ecto.Repo,
      otp_app: :revenue_cat,
      adapter: Ecto.Adapters.Postgres
  end

  defmodule TestEvent do
    use Ecto.Schema

    schema "revenuecat_webhook_events_integration" do
      field(:external_id, :string)
      field(:event_type, :string)
      field(:app_user_id, :string)
      field(:payload, :map)
      field(:processed_at, :utc_datetime)
      field(:sync_failed_at, :utc_datetime)
      field(:sync_error, :string)
      field(:last_sync_attempt_at, :utc_datetime)
      field(:sync_attempt_count, :integer, default: 0)

      timestamps(updated_at: false)
    end
  end

  setup_all do
    database_url = database_url!()

    Application.put_env(:revenue_cat, TestRepo,
      url: database_url,
      pool_size: 10,
      log: false
    )

    {:ok, _pid} = TestRepo.start_link()

    Ecto.Adapters.SQL.query!(TestRepo, "DROP TABLE IF EXISTS #{@table}", [])

    Ecto.Adapters.SQL.query!(
      TestRepo,
      """
      CREATE TABLE #{@table} (
        id BIGSERIAL PRIMARY KEY,
        external_id VARCHAR(255) NOT NULL,
        event_type VARCHAR(120),
        app_user_id VARCHAR(255),
        payload JSONB NOT NULL,
        processed_at TIMESTAMPTZ,
        sync_failed_at TIMESTAMPTZ,
        sync_error TEXT,
        last_sync_attempt_at TIMESTAMPTZ,
        sync_attempt_count INTEGER NOT NULL DEFAULT 0,
        inserted_at TIMESTAMP(6) WITHOUT TIME ZONE NOT NULL
      )
      """,
      []
    )

    Ecto.Adapters.SQL.query!(
      TestRepo,
      """
      CREATE UNIQUE INDEX #{@external_id_constraint_name}
        ON #{@table} (external_id)
      """,
      []
    )

    :ok
  end

  setup do
    Ecto.Adapters.SQL.query!(TestRepo, "DELETE FROM #{@table}", [])
    :ok
  end

  test "concurrent duplicate webhook submissions process the handler exactly once" do
    event_id = unique_event_id()
    payload = %{"event" => %{"id" => event_id, "type" => "INITIAL_PURCHASE"}}

    {:ok, call_counter} = Agent.start_link(fn -> 0 end)

    on_exit(fn ->
      if Process.alive?(call_counter), do: Agent.stop(call_counter)
    end)

    parent = self()

    handler = fn _event, _meta ->
      call_number = Agent.get_and_update(call_counter, fn count -> {count + 1, count + 1} end)
      send(parent, {:handler_called, call_number})

      if call_number == 1 do
        send(parent, :first_handler_blocking)

        receive do
          :release_first_handler -> :ok
        after
          5_000 -> exit(:handler_block_timeout)
        end
      end

      :ok
    end

    opts = [
      repo: TestRepo,
      schema: TestEvent,
      handle_event_fun: handler,
      external_id_constraint_name: @external_id_constraint_name
    ]

    task_1 = Task.async(fn -> RevenueCat.Webhook.process(payload, opts) end)

    assert_receive :first_handler_blocking, 2_000

    task_2 = Task.async(fn -> RevenueCat.Webhook.process(payload, opts) end)

    refute_receive {:handler_called, 2}, 300

    send(task_1.pid, :release_first_handler)

    results = [Task.await(task_1, 5_000), Task.await(task_2, 5_000)]

    assert Enum.count(results, &(&1 == {:ok, :processed})) == 1
    assert Enum.count(results, &(&1 == {:ok, :duplicate})) == 1
    assert Agent.get(call_counter, & &1) == 1

    count_result =
      Ecto.Adapters.SQL.query!(
        TestRepo,
        "SELECT COUNT(*) FROM #{@table} WHERE external_id = $1",
        [event_id]
      )

    assert count_result.rows == [[1]]

    row_result =
      Ecto.Adapters.SQL.query!(
        TestRepo,
        "SELECT processed_at, sync_attempt_count FROM #{@table} WHERE external_id = $1",
        [event_id]
      )

    assert [[processed_at, 1]] = row_result.rows
    refute is_nil(processed_at)
  end

  defp unique_event_id do
    "evt_pg_#{System.unique_integer([:positive])}"
  end

  defp database_url! do
    case System.get_env("REVENUE_CAT_TEST_DATABASE_URL") || System.get_env("DATABASE_URL") do
      nil ->
        raise """
        Missing REVENUE_CAT_TEST_DATABASE_URL (or DATABASE_URL) for integration tests.
        Example:
          REVENUE_CAT_TEST_DATABASE_URL=postgres://postgres:postgres@localhost:5432/revenue_cat_test \
            mix test --include integration test/revenue_cat/webhook_postgres_integration_test.exs
        """

      value when is_binary(value) ->
        normalized = String.trim(value)

        if normalized == "" do
          raise "REVENUE_CAT_TEST_DATABASE_URL cannot be blank for integration tests"
        else
          normalized
        end
    end
  end
end
