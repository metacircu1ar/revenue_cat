defmodule RevenueCat.Webhook do
  @moduledoc """
  RevenueCat webhook ingestion with deduplication and Ecto-backed persistence helpers.

  This module:

  - validates and extracts webhook event payload fields
  - inserts or fetches webhook event rows idempotently by `external_id`
  - executes host-defined event handling exactly once per event row
  - marks rows as processed/failed with sync attempt metadata

  ## Required options

  - `:repo` - your Ecto repo module
  - `:schema` - your webhook event schema module
  - `:handle_event_fun` - function `(event_map, event_meta_map) -> :ok | {:error, reason}`

  ## Optional options

  - `:create_changeset_fun` - defaults to `RevenueCat.Ecto.WebhookEvent.create_changeset/2`
  - `:external_id_constraint_name` - unique index/constraint name for `external_id` (default: `"revenuecat_webhook_events_external_id_idx"`)
  - `:synced_changeset_fun` - defaults to `RevenueCat.Ecto.WebhookEvent.synced_changeset/2`
  - `:failed_changeset_fun` - defaults to `RevenueCat.Ecto.WebhookEvent.failed_changeset/2`
  - `:lock_event_fun` - lock/load function for transaction safety
  - `:now_fun` - timestamp factory returning `DateTime.t()` or `NaiveDateTime.t()`
  """

  require Logger

  @type webhook_result :: :processed | :duplicate

  @spec process(map(), keyword()) :: {:ok, webhook_result()} | {:error, term()}
  def process(payload, opts) when is_map(payload) and is_list(opts) do
    with {:ok, repo} <- fetch_opt(opts, :repo),
         {:ok, schema} <- fetch_opt(opts, :schema),
         {:ok, handle_event_fun} <- fetch_opt(opts, :handle_event_fun),
         true <- is_function(handle_event_fun, 2),
         {:ok, event} <- extract_event(payload),
         {:ok, external_id} <- required_string_field(event, "id") do
      event_type = optional_string_field(event, "type")
      app_user_id = optional_string_field(event, "app_user_id")

      case get_or_create_webhook_event(repo, schema, external_id, event, payload, opts) do
        {:ok, webhook_event} ->
          process_stored_webhook_event(
            repo,
            schema,
            webhook_event,
            event,
            %{event_id: external_id, event_type: event_type, app_user_id: app_user_id},
            handle_event_fun,
            opts
          )

        {:error, reason} ->
          {:error, reason}
      end
    else
      false ->
        {:error, :invalid_handle_event_fun}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def process(_payload, _opts), do: {:error, :invalid_payload}

  defp get_or_create_webhook_event(repo, schema, external_id, event, payload, opts) do
    attrs = %{
      external_id: external_id,
      event_type: optional_string_field(event, "type"),
      app_user_id: optional_string_field(event, "app_user_id"),
      payload: payload
    }

    create_changeset_fun =
      Keyword.get(opts, :create_changeset_fun, fn schema_module, attrs ->
        RevenueCat.Ecto.WebhookEvent.create_changeset(
          schema_module,
          attrs,
          external_id_constraint_name: Keyword.get(opts, :external_id_constraint_name)
        )
      end)

    insert_fun =
      Keyword.get(opts, :insert_fun, fn repo_module, changeset ->
        repo_module.insert(changeset, on_conflict: :nothing, conflict_target: [:external_id])
      end)

    get_by_fun =
      Keyword.get(opts, :get_by_fun, fn repo_module, schema_module, id ->
        repo_module.get_by(schema_module, external_id: id)
      end)

    with {:ok, changeset} <- safe_create_changeset(schema, create_changeset_fun, attrs),
         {:ok, insert_result} <- safe_insert(insert_fun, repo, changeset),
         {:ok, webhook_event} <-
           normalize_insert_result(insert_result, get_by_fun, repo, schema, external_id) do
      {:ok, webhook_event}
    end
  end

  defp process_stored_webhook_event(
         repo,
         schema,
         webhook_event,
         event,
         event_meta,
         handle_event_fun,
         opts
       ) do
    safe_transaction(repo, fn ->
      lock_event_fun = Keyword.get(opts, :lock_event_fun, &default_lock_event/3)

      case safe_lock_event(lock_event_fun, repo, schema, webhook_event.id) do
        {:ok, locked_event} ->
          if is_nil(locked_event.processed_at) do
            case invoke_event_handler(handle_event_fun, event, event_meta) do
              :ok ->
                case mark_webhook_event_processed(repo, locked_event, opts) do
                  {:ok, _} -> :processed
                  {:error, _changeset} -> repo.rollback(:webhook_store_unavailable)
                end

              {:error, reason} ->
                case mark_webhook_event_failed(repo, locked_event, reason, opts) do
                  {:ok, _} -> {:sync_failed, reason}
                  {:error, _changeset} -> repo.rollback(reason)
                end
            end
          else
            :duplicate
          end

        {:error, :webhook_store_unavailable} ->
          repo.rollback(:webhook_store_unavailable)
      end
    end)
    |> case do
      {:ok, :processed} ->
        {:ok, :processed}

      {:ok, :duplicate} ->
        {:ok, :duplicate}

      {:ok, {:sync_failed, reason}} ->
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp default_lock_event(repo, schema, id),
    do: RevenueCat.Webhook.Lock.lock_event(repo, schema, id)

  defp safe_create_changeset(schema, create_changeset_fun, attrs) do
    case create_changeset_fun.(struct(schema), attrs) do
      changeset ->
        if changeset_like?(changeset) do
          {:ok, changeset}
        else
          {:error, :webhook_store_unavailable}
        end
    end
  rescue
    exception ->
      Logger.warning("RevenueCat.Webhook create_changeset failed: #{inspect(exception)}")
      {:error, :webhook_store_unavailable}
  end

  defp safe_insert(insert_fun, repo, changeset) do
    {:ok, insert_fun.(repo, changeset)}
  rescue
    exception ->
      Logger.warning("RevenueCat.Webhook insert failed: #{inspect(exception)}")
      {:error, :webhook_store_unavailable}
  end

  defp safe_get_by(get_by_fun, repo, schema, external_id) do
    {:ok, get_by_fun.(repo, schema, external_id)}
  rescue
    exception ->
      Logger.warning("RevenueCat.Webhook get_by failed: #{inspect(exception)}")
      {:error, :webhook_store_unavailable}
  end

  defp normalize_insert_result(
         {:ok, %{id: nil}},
         get_by_fun,
         repo,
         schema,
         external_id
       ) do
    with {:ok, webhook_event} <- safe_get_by(get_by_fun, repo, schema, external_id) do
      case webhook_event do
        nil -> {:error, :webhook_store_unavailable}
        row -> {:ok, row}
      end
    end
  end

  defp normalize_insert_result(
         {:ok, %{id: _} = webhook_event},
         _get_by_fun,
         _repo,
         _schema,
         _external_id
       ),
       do: {:ok, webhook_event}

  defp normalize_insert_result(
         {:error, value},
         _get_by_fun,
         _repo,
         _schema,
         _external_id
       ) do
    if changeset_like?(value) do
      {:error, :invalid_payload}
    else
      {:error, :webhook_store_unavailable}
    end
  end

  defp normalize_insert_result(_other, _get_by_fun, _repo, _schema, _external_id),
    do: {:error, :webhook_store_unavailable}

  defp changeset_like?(value) when is_map(value) do
    Map.get(value, :__struct__) == Ecto.Changeset and
      Map.has_key?(value, :valid?) and
      Map.has_key?(value, :errors)
  end

  defp changeset_like?(_value), do: false

  defp safe_lock_event(lock_event_fun, repo, schema, id) do
    {:ok, lock_event_fun.(repo, schema, id)}
  rescue
    exception ->
      Logger.warning("RevenueCat.Webhook lock_event failed: #{inspect(exception)}")
      {:error, :webhook_store_unavailable}
  end

  defp safe_transaction(repo, transaction_fun) do
    repo.transaction(transaction_fun)
  rescue
    exception ->
      Logger.warning("RevenueCat.Webhook transaction failed: #{inspect(exception)}")
      {:error, :webhook_store_unavailable}
  end

  defp invoke_event_handler(handle_event_fun, event, event_meta) do
    case handle_event_fun.(event, event_meta) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error, reason}

      other ->
        {:error, {:invalid_handle_event_result, other}}
    end
  rescue
    exception ->
      {:error, {:handler_crash, {:exception, exception}}}
  catch
    :throw, value ->
      {:error, {:handler_crash, {:throw, value}}}

    :exit, value ->
      {:error, {:handler_crash, {:exit, value}}}
  end

  defp mark_webhook_event_processed(repo, webhook_event, opts) do
    synced_changeset_fun =
      Keyword.get(opts, :synced_changeset_fun, &RevenueCat.Ecto.WebhookEvent.synced_changeset/2)

    update_fun = Keyword.get(opts, :update_fun, & &1.update(&2))

    now = now(opts)

    webhook_event
    |> synced_changeset_fun.(%{
      processed_at: now,
      sync_failed_at: nil,
      sync_error: nil,
      last_sync_attempt_at: now,
      sync_attempt_count: next_sync_attempt_count(webhook_event)
    })
    |> then(&update_fun.(repo, &1))
  end

  defp mark_webhook_event_failed(repo, webhook_event, reason, opts) do
    failed_changeset_fun =
      Keyword.get(opts, :failed_changeset_fun, &RevenueCat.Ecto.WebhookEvent.failed_changeset/2)

    update_fun = Keyword.get(opts, :update_fun, & &1.update(&2))

    now = now(opts)

    webhook_event
    |> failed_changeset_fun.(%{
      sync_failed_at: now,
      sync_error: normalize_sync_error(reason),
      last_sync_attempt_at: now,
      sync_attempt_count: next_sync_attempt_count(webhook_event)
    })
    |> then(&update_fun.(repo, &1))
  end

  defp now(opts) do
    now_fun = Keyword.get(opts, :now_fun, fn -> DateTime.utc_now() end)

    now_fun.()
    |> normalize_now()
  end

  defp normalize_now(%DateTime{} = timestamp), do: DateTime.truncate(timestamp, :second)

  defp normalize_now(%NaiveDateTime{} = timestamp) do
    timestamp
    |> DateTime.from_naive!("Etc/UTC")
    |> DateTime.truncate(:second)
  end

  defp normalize_now(other) do
    raise ArgumentError,
          "expected now_fun to return DateTime or NaiveDateTime, got: #{inspect(other)}"
  end

  defp next_sync_attempt_count(webhook_event) do
    (Map.get(webhook_event, :sync_attempt_count) || 0) + 1
  end

  defp normalize_sync_error(reason) do
    reason
    |> inspect()
    |> String.slice(0, 1000)
  end

  defp fetch_opt(opts, key) when is_list(opts) and is_atom(key) do
    case Keyword.fetch(opts, key) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, {:missing_option, key}}
    end
  end

  defp extract_event(%{"event" => event}) when is_map(event), do: {:ok, event}
  defp extract_event(_payload), do: {:error, :invalid_payload}

  defp required_string_field(map, key) when is_map(map) and is_binary(key) do
    case Map.get(map, key) do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> {:error, :invalid_payload}
          normalized -> {:ok, normalized}
        end

      value when is_integer(value) and value > 0 ->
        {:ok, Integer.to_string(value)}

      _ ->
        {:error, :invalid_payload}
    end
  end

  defp optional_string_field(map, key) when is_map(map) and is_binary(key) do
    case Map.get(map, key) do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> nil
          normalized -> normalized
        end

      value when is_integer(value) and value > 0 ->
        Integer.to_string(value)

      _ ->
        nil
    end
  end
end
