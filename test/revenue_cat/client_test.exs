defmodule RevenueCat.ClientTest do
  use ExUnit.Case, async: false

  setup do
    previous_revenuecat = Application.get_env(:revenue_cat, :revenuecat)

    Application.put_env(:revenue_cat, :revenuecat,
      secret_api_key: "secret_test_key",
      project_id: "proj_test_123"
    )

    on_exit(fn ->
      restore_env(:revenuecat, previous_revenuecat)
    end)

    :ok
  end

  describe "configurable client API" do
    test "new/1 normalizes blank and invalid option values" do
      client =
        RevenueCat.new(
          secret_api_key: "   ",
          project_id: "  ",
          base_url: "  ",
          req_options: :not_a_list
        )

      assert client.secret_api_key == nil
      assert client.project_id == nil
      assert client.base_url == "https://api.revenuecat.com/v2"
      assert client.req_options == []
    end

    test "new/0 builds default client" do
      client = RevenueCat.new()

      assert client.secret_api_key == nil
      assert client.project_id == nil
      assert client.base_url == "https://api.revenuecat.com/v2"
      assert client.req_options == []
    end

    test "uses client struct credentials for entitlement checks" do
      client =
        RevenueCat.new(
          secret_api_key: "secret_from_client",
          project_id: "proj_from_client"
        )

      set_req_stub(:revenuecat_client_struct_entitlement, fn conn ->
        assert conn.method == "GET"

        assert conn.request_path ==
                 "/v2/projects/proj_from_client/customers/7/active_entitlements"

        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_from_client"]

        Req.Test.json(conn, %{
          "object" => "list",
          "items" => [%{"entitlement_id" => "pro"}],
          "next_page" => nil
        })
      end)

      assert {:ok, true} = RevenueCat.has_active_entitlement(client, "7", "pro")
    end

    test "returns not_configured when client struct is missing credentials" do
      assert {:error, {:not_configured, :revenuecat_secret_api_key}} =
               RevenueCat.has_active_entitlement(
                 RevenueCat.new(project_id: "proj_only"),
                 "7",
                 "pro"
               )

      assert {:error, {:not_configured, :revenuecat_project_id}} =
               RevenueCat.has_active_entitlement(
                 RevenueCat.new(secret_api_key: "secret_only"),
                 "7",
                 "pro"
               )
    end

    test "uses per-call credentials for entitlement checks" do
      set_req_stub(:revenuecat_per_call_entitlement, fn conn ->
        assert conn.method == "GET"
        assert conn.request_path == "/v2/projects/proj_from_opts/customers/7/active_entitlements"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_from_opts"]

        Req.Test.json(conn, %{
          "object" => "list",
          "items" => [%{"entitlement_id" => "pro"}],
          "next_page" => nil
        })
      end)

      assert {:ok, true} =
               RevenueCat.has_active_entitlement("7", "pro",
                 secret_api_key: "secret_from_opts",
                 project_id: "proj_from_opts"
               )
    end

    test "uses per-call req options while keeping required auth headers" do
      set_req_stub(:revenuecat_per_call_req_options, fn conn ->
        assert conn.method == "DELETE"
        assert conn.request_path == "/v2/projects/proj_from_opts/customers/9"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_from_opts"]
        assert Plug.Conn.get_req_header(conn, "x-trace-id") == ["trace-123"]

        Req.Test.json(conn, %{})
      end)

      assert :ok =
               RevenueCat.delete_customer("9",
                 secret_api_key: "secret_from_opts",
                 project_id: "proj_from_opts",
                 req_options: [headers: [{"x-trace-id", "trace-123"}]]
               )
    end

    test "delete_customer/2 overrides global credentials with per-call opts" do
      Application.put_env(:revenue_cat, :revenuecat,
        secret_api_key: "secret_global",
        project_id: "proj_global"
      )

      set_req_stub(:revenuecat_delete_customer_opts_override, fn conn ->
        assert conn.method == "DELETE"
        assert conn.request_path == "/v2/projects/proj_from_opts/customers/9"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_from_opts"]
        Req.Test.json(conn, %{})
      end)

      assert :ok =
               RevenueCat.delete_customer("9",
                 secret_api_key: "secret_from_opts",
                 project_id: "proj_from_opts"
               )
    end

    test "deep-merges global and per-call req_option headers" do
      Application.put_env(:revenue_cat, :revenuecat,
        secret_api_key: "secret_test_key",
        project_id: "proj_test_123",
        req_options: [headers: [{"x-global", "g"}], receive_timeout: 15_000]
      )

      set_req_stub(:revenuecat_deep_merge_headers, fn conn ->
        assert conn.method == "DELETE"
        assert conn.request_path == "/v2/projects/proj_test_123/customers/9"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_test_key"]
        assert Plug.Conn.get_req_header(conn, "x-global") == ["g"]
        assert Plug.Conn.get_req_header(conn, "x-call") == ["c"]
        Req.Test.json(conn, %{})
      end)

      assert :ok =
               RevenueCat.delete_customer("9",
                 req_options: [headers: [{"x-call", "c"}], connect_options: [timeout: 100]]
               )
    end

    test "uses custom base_url from client struct" do
      client =
        RevenueCat.new(
          secret_api_key: "secret_from_client",
          project_id: "proj_from_client",
          base_url: "https://api.revenuecat.com/custom/v2"
        )

      set_req_stub(:revenuecat_custom_base_url, fn conn ->
        assert conn.method == "GET"

        assert conn.request_path ==
                 "/custom/v2/projects/proj_from_client/customers/7/active_entitlements"

        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_from_client"]

        Req.Test.json(conn, %{
          "object" => "list",
          "items" => [%{"entitlement_id" => "pro"}],
          "next_page" => nil
        })
      end)

      assert {:ok, true} = RevenueCat.has_active_entitlement(client, "7", "pro")
    end

    test "normalizes trailing slash in base_url" do
      client =
        RevenueCat.new(
          secret_api_key: "secret_from_client",
          project_id: "proj_from_client",
          base_url: "https://api.revenuecat.com/v2/"
        )

      set_req_stub(:revenuecat_base_url_trailing_slash, fn conn ->
        assert conn.request_path ==
                 "/v2/projects/proj_from_client/customers/7/active_entitlements"

        Req.Test.json(conn, %{
          "object" => "list",
          "items" => [%{"entitlement_id" => "pro"}],
          "next_page" => nil
        })
      end)

      assert {:ok, true} = RevenueCat.has_active_entitlement(client, "7", "pro")
    end

    test "follows root next_page using custom base_url host and port" do
      client =
        RevenueCat.new(
          secret_api_key: "secret_from_client",
          project_id: "proj_from_client",
          base_url: "http://localhost:8080/v2"
        )

      set_req_stub(:revenuecat_custom_host_port_next_page, fn conn ->
        if conn.request_path == "/v2/projects/proj_from_client/customers/7/active_entitlements" and
             conn.query_string == "" do
          Req.Test.json(conn, %{
            "object" => "list",
            "items" => [%{"entitlement_id" => "pro"}],
            "next_page" => "/v2/projects/proj_from_client/customers/7/active_entitlements?page=2"
          })
        else
          assert conn.request_path ==
                   "/v2/projects/proj_from_client/customers/7/active_entitlements"

          assert conn.query_string == "page=2"
          assert conn.host == "localhost"
          assert conn.port == 8080

          Req.Test.json(conn, %{
            "object" => "list",
            "items" => [%{"entitlement_id" => "pro"}],
            "next_page" => nil
          })
        end
      end)

      assert {:ok, true} = RevenueCat.has_active_entitlement(client, "7", "pro")
    end

    test "returns invalid_response for blank app_user_id with client struct" do
      client =
        RevenueCat.new(
          secret_api_key: "secret_from_client",
          project_id: "proj_from_client"
        )

      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement(client, "   ", "pro")
    end

    test "normalizes invalid custom headers without breaking required auth headers" do
      client =
        RevenueCat.new(
          secret_api_key: "secret_from_client",
          project_id: "proj_from_client",
          req_options: [headers: :invalid_headers]
        )

      set_req_stub(:revenuecat_invalid_custom_headers, fn conn ->
        assert conn.method == "DELETE"
        assert conn.request_path == "/v2/projects/proj_from_client/customers/9"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_from_client"]
        assert Plug.Conn.get_req_header(conn, "x-extra") == ["ok"]

        Req.Test.json(conn, %{})
      end)

      assert :ok =
               RevenueCat.delete_customer(
                 %{
                   client
                   | req_options: [headers: [{"x-extra", "ok"}, :bad_entry]]
                 },
                 "9"
               )
    end

    test "returns not_configured when client struct credentials are empty strings" do
      assert {:error, {:not_configured, :revenuecat_secret_api_key}} =
               RevenueCat.has_active_entitlement(
                 %RevenueCat{secret_api_key: "", project_id: "proj_only"},
                 "7",
                 "pro"
               )

      assert {:error, {:not_configured, :revenuecat_project_id}} =
               RevenueCat.has_active_entitlement(
                 %RevenueCat{secret_api_key: "secret_only", project_id: ""},
                 "7",
                 "pro"
               )
    end

    test "ignores non-list headers in client req_options" do
      set_req_stub(:revenuecat_non_list_headers, fn conn ->
        assert conn.method == "DELETE"
        assert conn.request_path == "/v2/projects/proj_from_client/customers/9"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_from_client"]
        assert Plug.Conn.get_req_header(conn, "x-extra") == []

        Req.Test.json(conn, %{})
      end)

      assert :ok =
               RevenueCat.delete_customer(
                 %RevenueCat{
                   secret_api_key: "secret_from_client",
                   project_id: "proj_from_client",
                   req_options: [headers: :invalid_headers]
                 },
                 "9"
               )
    end

    test "deletes customer using direct client-struct overload" do
      client =
        RevenueCat.new(
          secret_api_key: "secret_from_client",
          project_id: "proj_from_client"
        )

      set_req_stub(:revenuecat_delete_struct_overload, fn conn ->
        assert conn.method == "DELETE"
        assert conn.request_path == "/v2/projects/proj_from_client/customers/9"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_from_client"]
        Req.Test.json(conn, %{})
      end)

      assert :ok = RevenueCat.delete_customer(client, "9")
    end
  end

  describe "delete_customer/1" do
    test "returns :ok for 200 response" do
      set_req_stub(:revenuecat_delete_customer_200, fn conn ->
        assert conn.method == "DELETE"
        assert conn.request_path == "/v2/projects/proj_test_123/customers/9"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_test_key"]

        Req.Test.json(conn, %{"object" => "customer"})
      end)

      assert :ok = RevenueCat.delete_customer("9")
    end

    test "returns :ok for 204 response" do
      set_req_stub(:revenuecat_delete_customer_204, fn conn ->
        conn
        |> Plug.Conn.put_status(204)
        |> Req.Test.json(%{})
      end)

      assert :ok = RevenueCat.delete_customer("9")
    end

    test "treats 404 as idempotent success" do
      set_req_stub(:revenuecat_delete_customer_404, fn conn ->
        conn
        |> Plug.Conn.put_status(404)
        |> Req.Test.json(%{"message" => "not found"})
      end)

      assert :ok = RevenueCat.delete_customer("9")
    end

    test "returns upstream_error on non-success response" do
      set_req_stub(:revenuecat_delete_customer_500, fn conn ->
        conn
        |> Plug.Conn.put_status(500)
        |> Req.Test.json(%{"message" => "boom"})
      end)

      assert {:error, :upstream_error} = RevenueCat.delete_customer("9")
    end

    test "returns upstream_unavailable on transport error" do
      set_req_transport_error(:revenuecat_delete_customer_transport_error, :timeout)

      assert {:error, :upstream_unavailable} = RevenueCat.delete_customer("9")
    end

    test "returns not_configured when secret key is missing" do
      Application.put_env(:revenue_cat, :revenuecat, project_id: "proj_test_123")

      assert {:error, {:not_configured, :revenuecat_secret_api_key}} =
               RevenueCat.delete_customer("9")
    end

    test "returns not_configured when project id is missing" do
      Application.put_env(:revenue_cat, :revenuecat, secret_api_key: "secret_test_key")

      assert {:error, {:not_configured, :revenuecat_project_id}} = RevenueCat.delete_customer("9")
    end

    test "returns invalid_response when customer id is blank after trim" do
      assert {:error, :invalid_response} = RevenueCat.delete_customer("   ")
    end

    test "trims and url-encodes project and customer ids" do
      Application.put_env(:revenue_cat, :revenuecat,
        secret_api_key: "  secret_trimmed  ",
        project_id: " project/one "
      )

      set_req_stub(:revenuecat_delete_customer_encoded, fn conn ->
        assert conn.method == "DELETE"
        assert conn.request_path == "/v2/projects/project%2Fone/customers/user%2F9"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_trimmed"]

        Req.Test.json(conn, %{})
      end)

      assert :ok = RevenueCat.delete_customer(" user/9 ")
    end
  end

  describe "has_active_entitlement/2" do
    test "returns true when configured entitlement id is active" do
      set_req_stub(:revenuecat_entitlement_active_direct, fn conn ->
        assert conn.method == "GET"

        case conn.request_path do
          "/v2/projects/proj_test_123/customers/42/active_entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [%{"entitlement_id" => "pro"}],
              "next_page" => nil
            })

          other ->
            flunk("unexpected path #{inspect(other)}")
        end
      end)

      assert {:ok, true} = RevenueCat.has_active_entitlement("42", "pro")
    end

    test "returns false when configured value looks like entitlement id but is not active" do
      set_req_stub(:revenuecat_entitlement_id_format, fn conn ->
        case conn.request_path do
          "/v2/projects/proj_test_123/customers/42/active_entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [%{"entitlement_id" => "entlACTIVE"}],
              "next_page" => nil
            })

          "/v2/projects/proj_test_123/entitlements" ->
            flunk("entitlements endpoint should not be called for entitlement-id format")

          other ->
            flunk("unexpected path #{inspect(other)}")
        end
      end)

      assert {:ok, false} = RevenueCat.has_active_entitlement("42", "entlNOTACTIVE")
    end

    test "resolves configured lookup_key via entitlements endpoint" do
      set_req_stub(:revenuecat_lookup_key_resolution, fn conn ->
        case conn.request_path do
          "/v2/projects/proj_test_123/customers/7/active_entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [%{"entitlement_id" => "entlMATCH"}],
              "next_page" => nil
            })

          "/v2/projects/proj_test_123/entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [
                %{"id" => "entlMATCH", "lookup_key" => "pro", "display_name" => "Pro Plan"}
              ],
              "next_page" => nil
            })

          other ->
            flunk("unexpected path #{inspect(other)}")
        end
      end)

      assert {:ok, true} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "resolves configured display_name case-insensitively" do
      set_req_stub(:revenuecat_display_name_resolution, fn conn ->
        case conn.request_path do
          "/v2/projects/proj_test_123/customers/7/active_entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [%{"entitlement_id" => "entlMATCH"}],
              "next_page" => nil
            })

          "/v2/projects/proj_test_123/entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [
                %{
                  "id" => "entlMATCH",
                  "lookup_key" => "another_key",
                  "display_name" => "  Pro Annual  "
                }
              ],
              "next_page" => nil
            })

          other ->
            flunk("unexpected path #{inspect(other)}")
        end
      end)

      assert {:ok, true} = RevenueCat.has_active_entitlement("7", "pro annual")
    end

    test "returns not_configured when configured entitlement is blank" do
      set_req_stub(:revenuecat_blank_entitlement, fn conn ->
        assert conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements"

        Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => nil})
      end)

      assert {:error, {:not_configured, :revenuecat_entitlement_id}} =
               RevenueCat.has_active_entitlement("7", "   ")
    end

    test "returns not_configured when entitlement cannot be resolved" do
      set_req_stub(:revenuecat_unresolvable_entitlement, fn conn ->
        case conn.request_path do
          "/v2/projects/proj_test_123/customers/7/active_entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [%{"entitlement_id" => "entlMATCH"}],
              "next_page" => nil
            })

          "/v2/projects/proj_test_123/entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [
                %{
                  "id" => "entlDIFFERENT",
                  "lookup_key" => "different",
                  "display_name" => "Different"
                }
              ],
              "next_page" => nil
            })

          other ->
            flunk("unexpected path #{inspect(other)}")
        end
      end)

      assert {:error, {:not_configured, :revenuecat_entitlement_id}} =
               RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns error when secret key is missing" do
      Application.put_env(:revenue_cat, :revenuecat, project_id: "proj_test_123")

      assert {:error, {:not_configured, :revenuecat_secret_api_key}} =
               RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns error when project id is missing" do
      Application.put_env(:revenue_cat, :revenuecat, secret_api_key: "secret_test_key")

      assert {:error, {:not_configured, :revenuecat_project_id}} =
               RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns invalid_response when app_user_id is blank after trim" do
      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement("   ", "pro")
    end

    test "returns upstream_error when active_entitlements endpoint returns non-200" do
      set_req_stub(:revenuecat_active_entitlements_500, fn conn ->
        conn
        |> Plug.Conn.put_status(500)
        |> Req.Test.json(%{"message" => "boom"})
      end)

      assert {:error, :upstream_error} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns upstream_unavailable on transport error for active_entitlements" do
      set_req_transport_error(:revenuecat_active_entitlements_timeout, :timeout)

      assert {:error, :upstream_unavailable} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns invalid_response when list response shape is invalid" do
      set_req_stub(:revenuecat_invalid_list_shape, fn conn ->
        Req.Test.json(conn, %{"object" => "not_list", "items" => []})
      end)

      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns invalid_response when 200 response body is not a map" do
      set_req_stub(:revenuecat_non_map_json_body, fn conn ->
        Req.Test.json(conn, [%{"entitlement_id" => "pro"}])
      end)

      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns invalid_response when 200 response body is plain text" do
      set_req_stub(:revenuecat_plain_text_body, fn conn ->
        Req.Test.text(conn, "not json")
      end)

      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns invalid_response when active entitlement item shape is invalid" do
      set_req_stub(:revenuecat_invalid_active_item, fn conn ->
        Req.Test.json(conn, %{
          "object" => "list",
          "items" => [%{"entitlement_id" => ""}],
          "next_page" => nil
        })
      end)

      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns invalid_response when next_page has invalid type" do
      set_req_stub(:revenuecat_invalid_next_page_type, fn conn ->
        Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => 123})
      end)

      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "follows absolute next_page url" do
      set_req_stub(:revenuecat_absolute_next_page, fn conn ->
        if conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements" and
             conn.query_string == "" do
          Req.Test.json(conn, %{
            "object" => "list",
            "items" => [],
            "next_page" =>
              "https://api.revenuecat.com/v2/projects/proj_test_123/customers/7/active_entitlements?page=2"
          })
        else
          assert conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements"
          assert conn.query_string == "page=2"

          Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => nil})
        end
      end)

      assert {:ok, false} = RevenueCat.has_active_entitlement("7", "entlLOOKUP")
    end

    test "returns invalid_response when absolute next_page is off-origin" do
      set_req_stub(:revenuecat_off_origin_next_page, fn conn ->
        if conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements" and
             conn.query_string == "" do
          Req.Test.json(conn, %{
            "object" => "list",
            "items" => [],
            "next_page" =>
              "https://evil.example.com/v2/projects/proj_test_123/customers/7/active_entitlements?page=2"
          })
        else
          flunk("off-origin next_page must not be followed")
        end
      end)

      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "follows /v2-prefixed next_page url" do
      set_req_stub(:revenuecat_v2_prefixed_next_page, fn conn ->
        if conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements" and
             conn.query_string == "" do
          Req.Test.json(conn, %{
            "object" => "list",
            "items" => [],
            "next_page" => "/v2/projects/proj_test_123/customers/7/active_entitlements?page=2"
          })
        else
          assert conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements"
          assert conn.query_string == "page=2"

          Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => nil})
        end
      end)

      assert {:ok, false} = RevenueCat.has_active_entitlement("7", "entlLOOKUP")
    end

    test "follows root-prefixed next_page url" do
      set_req_stub(:revenuecat_root_prefixed_next_page, fn conn ->
        if conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements" and
             conn.query_string == "" do
          Req.Test.json(conn, %{
            "object" => "list",
            "items" => [],
            "next_page" => "/projects/proj_test_123/customers/7/active_entitlements?page=2"
          })
        else
          assert conn.request_path == "/projects/proj_test_123/customers/7/active_entitlements"
          assert conn.query_string == "page=2"

          Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => nil})
        end
      end)

      assert {:ok, false} = RevenueCat.has_active_entitlement("7", "entlLOOKUP")
    end

    test "follows relative next_page token" do
      set_req_stub(:revenuecat_relative_next_page, fn conn ->
        if conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements" and
             conn.query_string == "" do
          Req.Test.json(conn, %{
            "object" => "list",
            "items" => [],
            "next_page" => "projects/proj_test_123/customers/7/active_entitlements?page=2"
          })
        else
          assert conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements"
          assert conn.query_string == "page=2"

          Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => nil})
        end
      end)

      assert {:ok, false} = RevenueCat.has_active_entitlement("7", "entlLOOKUP")
    end

    test "returns invalid_response when pagination loops" do
      set_req_stub(:revenuecat_looped_pagination, fn conn ->
        if conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements" and
             conn.query_string == "" do
          Req.Test.json(conn, %{
            "object" => "list",
            "items" => [],
            "next_page" =>
              "https://api.revenuecat.com/v2/projects/proj_test_123/customers/7/active_entitlements"
          })
        else
          flunk("unexpected request #{inspect({conn.request_path, conn.query_string})}")
        end
      end)

      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns invalid_response when entitlements descriptor has missing id" do
      set_req_stub(:revenuecat_missing_entitlement_id, fn conn ->
        case conn.request_path do
          "/v2/projects/proj_test_123/customers/7/active_entitlements" ->
            Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => nil})

          "/v2/projects/proj_test_123/entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [%{"id" => "  ", "lookup_key" => "pro"}],
              "next_page" => nil
            })

          other ->
            flunk("unexpected path #{inspect(other)}")
        end
      end)

      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns invalid_response when entitlements descriptor id is non-binary" do
      set_req_stub(:revenuecat_non_binary_entitlement_id, fn conn ->
        case conn.request_path do
          "/v2/projects/proj_test_123/customers/7/active_entitlements" ->
            Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => nil})

          "/v2/projects/proj_test_123/entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [%{"id" => 123, "lookup_key" => "pro"}],
              "next_page" => nil
            })

          other ->
            flunk("unexpected path #{inspect(other)}")
        end
      end)

      assert {:error, :invalid_response} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "handles nil/blank/non-binary optional entitlement fields in entitlement descriptors" do
      set_req_stub(:revenuecat_optional_descriptor_fields, fn conn ->
        case conn.request_path do
          "/v2/projects/proj_test_123/customers/7/active_entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [%{"entitlement_id" => "entlACTIVE"}],
              "next_page" => nil
            })

          "/v2/projects/proj_test_123/entitlements" ->
            Req.Test.json(conn, %{
              "object" => "list",
              "items" => [
                %{
                  "id" => "pro_id",
                  "lookup_key" => "   ",
                  "display_name" => 123
                }
              ],
              "next_page" => nil
            })

          other ->
            flunk("unexpected path #{inspect(other)}")
        end
      end)

      assert {:error, {:not_configured, :revenuecat_entitlement_id}} =
               RevenueCat.has_active_entitlement("7", "pro_value")
    end

    test "treats whitespace next_page as end of pagination" do
      set_req_stub(:revenuecat_whitespace_next_page, fn conn ->
        assert conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements"
        assert conn.query_string == ""

        Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => "   "})
      end)

      assert {:ok, false} = RevenueCat.has_active_entitlement("7", "entlLOOKUP")
    end

    test "returns upstream_error when entitlements endpoint returns non-200" do
      set_req_stub(:revenuecat_entitlements_500, fn conn ->
        case conn.request_path do
          "/v2/projects/proj_test_123/customers/7/active_entitlements" ->
            Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => nil})

          "/v2/projects/proj_test_123/entitlements" ->
            conn
            |> Plug.Conn.put_status(500)
            |> Req.Test.json(%{"message" => "boom"})

          other ->
            flunk("unexpected path #{inspect(other)}")
        end
      end)

      assert {:error, :upstream_error} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "returns false when active_entitlements endpoint responds 404 for unknown subscriber" do
      set_req_stub(:revenuecat_active_entitlements_404, fn conn ->
        conn
        |> Plug.Conn.put_status(404)
        |> Req.Test.json(%{"message" => "unknown subscriber"})
      end)

      assert {:ok, false} = RevenueCat.has_active_entitlement("7", "entlPRO")
    end

    test "returns upstream_error when entitlements endpoint responds 404" do
      set_req_stub(:revenuecat_entitlements_404, fn conn ->
        case conn.request_path do
          "/v2/projects/proj_test_123/customers/7/active_entitlements" ->
            Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => nil})

          "/v2/projects/proj_test_123/entitlements" ->
            conn
            |> Plug.Conn.put_status(404)
            |> Req.Test.json(%{"message" => "not found"})

          other ->
            flunk("unexpected path #{inspect(other)}")
        end
      end)

      assert {:error, :upstream_error} = RevenueCat.has_active_entitlement("7", "pro")
    end

    test "trims secret and project config values" do
      Application.put_env(:revenue_cat, :revenuecat,
        secret_api_key: "  secret_trimmed  ",
        project_id: "  proj_test_123  "
      )

      set_req_stub(:revenuecat_trimmed_config, fn conn ->
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret_trimmed"]
        assert conn.request_path == "/v2/projects/proj_test_123/customers/7/active_entitlements"

        Req.Test.json(conn, %{"object" => "list", "items" => [], "next_page" => nil})
      end)

      assert {:error, {:not_configured, :revenuecat_entitlement_id}} =
               RevenueCat.has_active_entitlement("7", "")
    end
  end

  describe "behaviour conformance" do
    test "exports required RevenueCat.Client callback arities" do
      functions = RevenueCat.__info__(:functions)

      assert {:has_active_entitlement, 2} in functions
      assert {:delete_customer, 1} in functions
    end
  end

  defp set_req_stub(name, stub_fun) do
    previous = Req.default_options()
    Req.default_options(plug: {Req.Test, name}, retry: false)
    Req.Test.stub(name, stub_fun)

    on_exit(fn ->
      Req.default_options(previous)
    end)
  end

  defp set_req_transport_error(name, reason) do
    set_req_stub(name, fn conn ->
      Req.Test.transport_error(conn, reason)
    end)
  end

  defp restore_env(key, nil), do: Application.delete_env(:revenue_cat, key)
  defp restore_env(key, value), do: Application.put_env(:revenue_cat, key, value)
end
