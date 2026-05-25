Mix.Task.run("app.start")

unless Code.ensure_loaded?(Req.Test) do
  raise "Req.Test must be available in no-Ecto runtime smoke fixture"
end

ecto_available? = Code.ensure_loaded?(Ecto.Changeset)
IO.puts("ECTO_AVAILABLE=#{ecto_available?}")

if ecto_available? do
  raise "Expected Ecto to be unavailable in no-Ecto runtime smoke fixture"
end

Req.Test.stub(:no_ecto_entitlement_smoke, fn conn ->
  if conn.method != "GET" do
    raise "Expected GET for entitlement check, got #{conn.method}"
  end

  Req.Test.json(conn, %{
    "object" => "list",
    "items" => [%{"entitlement_id" => "pro"}],
    "next_page" => nil
  })
end)

Req.default_options(plug: {Req.Test, :no_ecto_entitlement_smoke}, retry: false)

client =
  RevenueCat.new(
    secret_api_key: "secret_from_fixture",
    project_id: "project_from_fixture"
  )

case RevenueCat.has_active_entitlement(client, "user_123", "pro") do
  {:ok, true} ->
    :ok

  other ->
    raise "Expected entitlement check to return {:ok, true}, got: #{inspect(other)}"
end

Req.Test.stub(:no_ecto_delete_smoke, fn conn ->
  if conn.method != "DELETE" do
    raise "Expected DELETE for customer delete, got #{conn.method}"
  end

  Req.Test.json(conn, %{})
end)

Req.default_options(plug: {Req.Test, :no_ecto_delete_smoke}, retry: false)

case RevenueCat.delete_customer(client, "user_123") do
  :ok ->
    :ok

  other ->
    raise "Expected delete_customer to return :ok, got: #{inspect(other)}"
end

defmodule NoEctoRepo do
end

defmodule NoEctoWebhookSchema do
  defstruct [
    :id,
    :external_id,
    :event_type,
    :app_user_id,
    :payload,
    :processed_at,
    :sync_failed_at,
    :sync_error,
    :last_sync_attempt_at,
    :sync_attempt_count
  ]
end

payload = %{"event" => %{"id" => "evt_no_ecto_runtime", "type" => "INITIAL_PURCHASE"}}

case RevenueCat.Webhook.process(payload,
       repo: NoEctoRepo,
       schema: NoEctoWebhookSchema,
       handle_event_fun: fn _event, _meta -> :ok end
     ) do
  {:error, :webhook_store_unavailable} ->
    :ok

  other ->
    raise "Expected webhook_store_unavailable without Ecto, got: #{inspect(other)}"
end

IO.puts("NO_ECTO_RUNTIME_SMOKE_OK")
