defmodule RevenueCat.WebhookTest do
  use ExUnit.Case, async: false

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
      field(:sync_attempt_count, :integer, default: 0)

      timestamps(updated_at: false)
    end
  end

  defmodule FakeRepo do
    def put_agent(agent_pid), do: Process.put({__MODULE__, :agent}, agent_pid)
    def set_id_mode(id_mode), do: Agent.update(agent!(), &Map.put(&1, :id_mode, id_mode))
    def last_query_lock(), do: Agent.get(agent!(), &List.first(Map.get(&1, :query_locks, [])))

    def fetch!(id) do
      state = Agent.get(agent!(), & &1)
      Map.fetch!(state.events, id)
    end

    def insert(changeset, opts) do
      if changeset.valid? do
        attrs = Ecto.Changeset.apply_changes(changeset)

        Agent.get_and_update(agent!(), fn state ->
          existing =
            Enum.find(state.events, fn {_id, event} -> event.external_id == attrs.external_id end)

          cond do
            existing && Keyword.get(opts, :on_conflict) == :nothing ->
              {{:ok, %{attrs | id: nil}}, state}

            existing ->
              {{:error, changeset}, state}

            true ->
              id = next_id(state)

              stored = %{
                attrs
                | id: id,
                  sync_attempt_count: attrs.sync_attempt_count || 0
              }

              {
                {:ok, stored},
                %{state | next_id: state.next_id + 1, events: Map.put(state.events, id, stored)}
              }
          end
        end)
      else
        {:error, changeset}
      end
    end

    def get_by(_schema, external_id: external_id) do
      state = Agent.get(agent!(), & &1)

      state.events
      |> Map.values()
      |> Enum.find(&(&1.external_id == external_id))
    end

    def transaction(fun) do
      try do
        {:ok, fun.()}
      catch
        :throw, {:rollback, reason} ->
          {:error, reason}
      end
    end

    def rollback(reason), do: throw({:rollback, reason})

    def one!(query) do
      Agent.update(agent!(), fn state ->
        locks = Map.get(state, :query_locks, [])
        Map.put(state, :query_locks, [Map.get(query, :lock) | locks])
      end)

      id =
        case query.wheres do
          [%Ecto.Query.BooleanExpr{params: [{value, _} | _]}] when is_integer(value) ->
            value

          [%Ecto.Query.BooleanExpr{params: [{value, _} | _]}] ->
            value

          _ ->
            nil
        end

      if not is_nil(id) do
        fetch!(id)
      else
        state = Agent.get(agent!(), & &1)

        state.events
        |> Map.values()
        |> Enum.max_by(& &1.id)
      end
    end

    def get!(_schema, id, _opts) do
      fetch!(id)
    end

    def update(changeset) do
      if changeset.valid? do
        updated = Ecto.Changeset.apply_changes(changeset)

        Agent.update(agent!(), fn state ->
          %{state | events: Map.put(state.events, updated.id, updated)}
        end)

        {:ok, updated}
      else
        {:error, changeset}
      end
    end

    defp agent! do
      Process.get({__MODULE__, :agent}) || raise "missing fake repo agent"
    end

    defp next_id(%{id_mode: :binary, next_id: next_id}) do
      "id_#{next_id}"
    end

    defp next_id(%{next_id: next_id}) do
      next_id
    end
  end

  defmodule TransactionRaisingRepo do
    def transaction(_fun), do: raise("db unavailable")
    def rollback(reason), do: throw({:rollback, reason})
  end

  setup do
    {:ok, agent} =
      Agent.start_link(fn -> %{next_id: 1, events: %{}, id_mode: :integer, query_locks: []} end)

    FakeRepo.put_agent(agent)

    on_exit(fn ->
      if Process.alive?(agent), do: Agent.stop(agent)
      Process.delete({FakeRepo, :agent})
      Process.delete(:webhook_test_handler_mode)
    end)

    :ok
  end

  test "requires repo option" do
    assert {:error, {:missing_option, :repo}} = RevenueCat.Webhook.process(%{}, [])
  end

  test "requires schema option" do
    assert {:error, {:missing_option, :schema}} =
             RevenueCat.Webhook.process(%{}, repo: FakeRepo)
  end

  test "requires handle_event_fun option" do
    assert {:error, {:missing_option, :handle_event_fun}} =
             RevenueCat.Webhook.process(%{}, repo: FakeRepo, schema: Event)
  end

  test "returns invalid_handle_event_fun when handler arity is wrong" do
    assert {:error, :invalid_handle_event_fun} =
             RevenueCat.Webhook.process(%{},
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event -> :ok end
             )
  end

  test "returns invalid_payload for malformed payload shape" do
    assert {:error, :invalid_payload} =
             RevenueCat.Webhook.process(%{"event" => "not-a-map"},
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end
             )

    assert {:error, :invalid_payload} =
             RevenueCat.Webhook.process("not-a-map",
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end
             )

    assert {:error, :invalid_payload} =
             RevenueCat.Webhook.process(%{"event" => %{"id" => "   "}},
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end
             )

    assert {:error, :invalid_payload} =
             RevenueCat.Webhook.process(%{"event" => %{"id" => %{}}},
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end
             )
  end

  test "processes a new event and marks it as processed" do
    payload = %{"event" => %{"id" => "evt_1", "type" => "INITIAL_PURCHASE", "app_user_id" => "9"}}

    now = ~U[2026-05-25 10:00:00Z]

    assert {:ok, :processed} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn event, meta ->
                 send(self(), {:handled, event, meta})
                 :ok
               end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end,
               now_fun: fn -> now end
             )

    assert_received {
      :handled,
      %{"id" => "evt_1", "type" => "INITIAL_PURCHASE", "app_user_id" => "9"},
      %{event_id: "evt_1", event_type: "INITIAL_PURCHASE", app_user_id: "9"}
    }

    row = FakeRepo.fetch!(1)
    assert row.external_id == "evt_1"
    assert row.event_type == "INITIAL_PURCHASE"
    assert row.app_user_id == "9"
    assert row.processed_at == now
    assert row.sync_attempt_count == 1
    assert is_nil(row.sync_failed_at)
    assert is_nil(row.sync_error)
  end

  test "treats already processed event as duplicate" do
    payload = %{"event" => %{"id" => "evt_dupe", "type" => "RENEWAL"}}

    handler = fn _event, _meta ->
      send(self(), :handled_once)
      :ok
    end

    assert {:ok, :processed} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: handler,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )

    assert_received :handled_once

    assert {:ok, :duplicate} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta ->
                 flunk("handler should not run for duplicate events")
               end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )
  end

  test "accepts integer event id by normalizing to string" do
    payload = %{"event" => %{"id" => 123, "type" => "INITIAL_PURCHASE", "app_user_id" => 456}}

    assert {:ok, :processed} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )

    row = FakeRepo.fetch!(1)
    assert row.external_id == "123"
    assert row.app_user_id == "456"
  end

  test "normalizes blank optional event fields to nil" do
    payload = %{"event" => %{"id" => "evt_blank_optional", "type" => "  ", "app_user_id" => "  "}}

    assert {:ok, :processed} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )

    row = FakeRepo.fetch!(1)
    assert is_nil(row.event_type)
    assert is_nil(row.app_user_id)
  end

  test "marks event failed when handler returns error" do
    payload = %{"event" => %{"id" => "evt_fail", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :timeout} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> {:error, :timeout} end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )

    row = FakeRepo.fetch!(1)
    assert is_nil(row.processed_at)
    assert not is_nil(row.sync_failed_at)
    assert row.sync_error =~ ":timeout"
    assert row.sync_attempt_count == 1
  end

  test "retries a previously failed event and then marks it processed" do
    payload = %{"event" => %{"id" => "evt_retry", "type" => "INITIAL_PURCHASE"}}

    Process.put(:webhook_test_handler_mode, :fail)

    handler = fn _event, _meta ->
      case Process.get(:webhook_test_handler_mode) do
        :fail -> {:error, :timeout}
        :ok -> :ok
      end
    end

    assert {:error, :timeout} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: handler,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )

    Process.put(:webhook_test_handler_mode, :ok)

    assert {:ok, :processed} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: handler,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )

    row = FakeRepo.fetch!(1)
    assert not is_nil(row.processed_at)
    assert is_nil(row.sync_failed_at)
    assert is_nil(row.sync_error)
    assert row.sync_attempt_count == 2
  end

  test "treats non-standard handler return as failure" do
    payload = %{"event" => %{"id" => "evt_weird", "type" => "INITIAL_PURCHASE"}}

    assert {:error, {:invalid_handle_event_result, :unexpected}} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :unexpected end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )

    row = FakeRepo.fetch!(1)
    assert row.sync_error =~ "invalid_handle_event_result"
  end

  test "returns webhook_store_unavailable when create changeset callback raises" do
    payload = %{"event" => %{"id" => "evt_bad", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               create_changeset_fun: fn _schema, _attrs ->
                 raise "boom"
               end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )
  end

  test "returns webhook_store_unavailable when create changeset callback returns non-changeset" do
    payload = %{"event" => %{"id" => "evt_bad_return", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               create_changeset_fun: fn _schema, _attrs -> :not_a_changeset end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )
  end

  test "returns webhook_store_unavailable when insert callback raises" do
    payload = %{"event" => %{"id" => "evt_insert_raise", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               insert_fun: fn _repo, _changeset -> raise "db down" end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )
  end

  test "returns webhook_store_unavailable when insert callback returns non-changeset error tuple" do
    payload = %{
      "event" => %{"id" => "evt_insert_non_changeset_error", "type" => "INITIAL_PURCHASE"}
    }

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               insert_fun: fn _repo, _changeset -> {:error, :db_down} end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )
  end

  test "returns webhook_store_unavailable when insert callback returns malformed result" do
    payload = %{"event" => %{"id" => "evt_insert_malformed", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               insert_fun: fn _repo, _changeset -> :malformed end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )
  end

  test "returns invalid_payload when insert callback returns changeset error tuple" do
    payload = %{"event" => %{"id" => "evt_insert_error", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :invalid_payload} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               insert_fun: fn _repo, changeset -> {:error, changeset} end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )
  end

  test "passes external_id_constraint_name into default create changeset helper" do
    payload = %{"event" => %{"id" => "evt_custom_constraint", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :invalid_payload} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               external_id_constraint_name: "revenuecat_webhook_events_external_id_index",
               insert_fun: fn _repo, changeset ->
                 assert [constraint] = changeset.constraints
                 assert constraint.constraint == "revenuecat_webhook_events_external_id_index"
                 {:error, changeset}
               end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )
  end

  test "returns webhook_store_unavailable when get_by callback raises after conflict insert" do
    payload = %{"event" => %{"id" => "evt_get_by_raise", "type" => "RENEWAL"}}

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               insert_fun: fn _repo, _changeset -> {:ok, %Event{id: nil}} end,
               get_by_fun: fn _repo, _schema, _external_id -> raise "db down" end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )
  end

  test "returns webhook_store_unavailable when processed update fails" do
    payload = %{"event" => %{"id" => "evt_update_fail", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end,
               update_fun: fn _repo, changeset ->
                 if Map.has_key?(changeset.changes, :processed_at) do
                   {:error, changeset}
                 else
                   FakeRepo.update(changeset)
                 end
               end
             )

    row = FakeRepo.fetch!(1)
    assert is_nil(row.processed_at)
  end

  test "returns original reason when failed update fails" do
    payload = %{"event" => %{"id" => "evt_failed_update_fail", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :timeout} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> {:error, :timeout} end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end,
               update_fun: fn _repo, changeset ->
                 if Map.has_key?(changeset.changes, :sync_failed_at) do
                   {:error, changeset}
                 else
                   FakeRepo.update(changeset)
                 end
               end
             )

    row = FakeRepo.fetch!(1)
    assert is_nil(row.processed_at)
    assert is_nil(row.sync_failed_at)
  end

  test "rolls back with invalid handler result reason when failed update fails in that branch" do
    payload = %{
      "event" => %{"id" => "evt_invalid_handler_update_fail", "type" => "INITIAL_PURCHASE"}
    }

    assert {:error, {:invalid_handle_event_result, :weird}} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :weird end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end,
               update_fun: fn _repo, changeset ->
                 if Map.has_key?(changeset.changes, :sync_failed_at) do
                   {:error, changeset}
                 else
                   FakeRepo.update(changeset)
                 end
               end
             )
  end

  test "returns webhook_store_unavailable when conflict row cannot be fetched" do
    payload = %{"event" => %{"id" => "evt_conflict_missing", "type" => "RENEWAL"}}

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               insert_fun: fn _repo, _changeset -> {:ok, %Event{id: nil}} end,
               get_by_fun: fn _repo, _schema, _external_id -> nil end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )
  end

  test "uses default lock_event implementation when lock_event_fun is not provided" do
    payload = %{"event" => %{"id" => "evt_default_lock", "type" => "RENEWAL"}}

    assert {:ok, :processed} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end
             )

    assert FakeRepo.last_query_lock() == "FOR UPDATE"
  end

  # NOTE: exact concurrency semantics are validated with real DB integration
  # (row-level locks inside transactions); FakeRepo is a deterministic unit-test fake.

  test "returns webhook_store_unavailable when lock callback raises" do
    payload = %{"event" => %{"id" => "evt_lock_raise", "type" => "RENEWAL"}}

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               lock_event_fun: fn _repo, _schema, _id -> raise "lock failed" end
             )
  end

  test "uses default lock_event implementation with binary ids" do
    FakeRepo.set_id_mode(:binary)

    payload = %{"event" => %{"id" => "evt_default_lock_binary", "type" => "RENEWAL"}}

    assert {:ok, :processed} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end
             )

    row = FakeRepo.get_by(Event, external_id: "evt_default_lock_binary")
    assert is_binary(row.id)
    assert FakeRepo.last_query_lock() == "FOR UPDATE"
  end

  test "accepts now_fun returning NaiveDateTime" do
    payload = %{"event" => %{"id" => "evt_naive_now", "type" => "RENEWAL"}}
    now = ~N[2026-05-25 20:00:00]

    assert {:ok, :processed} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end,
               now_fun: fn -> now end
             )

    row = FakeRepo.get_by(Event, external_id: "evt_naive_now")
    assert row.processed_at == DateTime.from_naive!(now, "Etc/UTC")
  end

  test "accepts now_fun returning NaiveDateTime.utc_now/0" do
    payload = %{"event" => %{"id" => "evt_naive_now_dynamic", "type" => "RENEWAL"}}

    assert {:ok, :processed} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end,
               now_fun: fn -> NaiveDateTime.utc_now() end
             )

    row = FakeRepo.get_by(Event, external_id: "evt_naive_now_dynamic")
    assert %DateTime{} = row.processed_at
  end

  test "marks failed and returns error when handler raises exception" do
    payload = %{"event" => %{"id" => "evt_handler_raise", "type" => "INITIAL_PURCHASE"}}

    assert {:error, {:handler_crash, {:exception, %RuntimeError{message: "boom"}}}} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> raise "boom" end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )

    row = FakeRepo.fetch!(1)
    assert is_nil(row.processed_at)
    assert not is_nil(row.sync_failed_at)
    assert row.sync_error =~ "handler_crash"
  end

  test "marks failed and returns error when handler throws" do
    payload = %{"event" => %{"id" => "evt_handler_throw", "type" => "INITIAL_PURCHASE"}}

    assert {:error, {:handler_crash, {:throw, :boom}}} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> throw(:boom) end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )

    row = FakeRepo.fetch!(1)
    assert is_nil(row.processed_at)
    assert not is_nil(row.sync_failed_at)
    assert row.sync_error =~ "handler_crash"
  end

  test "marks failed and returns error when handler exits" do
    payload = %{"event" => %{"id" => "evt_handler_exit", "type" => "INITIAL_PURCHASE"}}

    assert {:error, {:handler_crash, {:exit, :boom}}} =
             RevenueCat.Webhook.process(payload,
               repo: FakeRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> exit(:boom) end,
               lock_event_fun: fn _repo, _schema, id -> FakeRepo.fetch!(id) end
             )

    row = FakeRepo.fetch!(1)
    assert is_nil(row.processed_at)
    assert not is_nil(row.sync_failed_at)
    assert row.sync_error =~ "handler_crash"
  end

  test "returns webhook_store_unavailable when repo transaction raises" do
    payload = %{"event" => %{"id" => "evt_tx_raise", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: TransactionRaisingRepo,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end,
               insert_fun: fn _repo, changeset ->
                 FakeRepo.insert(changeset,
                   on_conflict: :nothing,
                   conflict_target: [:external_id]
                 )
               end,
               get_by_fun: fn _repo, _schema, external_id ->
                 FakeRepo.get_by(Event, external_id: external_id)
               end
             )
  end

  test "returns webhook_store_unavailable when repo option is not a module" do
    payload = %{"event" => %{"id" => "evt_bad_repo", "type" => "INITIAL_PURCHASE"}}

    assert {:error, :webhook_store_unavailable} =
             RevenueCat.Webhook.process(payload,
               repo: :not_a_module,
               schema: Event,
               handle_event_fun: fn _event, _meta -> :ok end
             )
  end
end
