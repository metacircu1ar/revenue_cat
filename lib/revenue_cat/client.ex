defmodule RevenueCat.Client do
  @moduledoc """
  Behaviour for RevenueCat client adapters.

  Required callbacks cover the simple global-config API.
  Optional callbacks cover the public overloads (`opts` and client-struct forms).
  """

  @type client_or_app_user_id :: RevenueCat.t() | String.t()
  @type entitlement_or_options :: String.t() | keyword()
  @type app_user_id_or_options :: String.t() | keyword()

  @callback has_active_entitlement(String.t(), String.t()) ::
              {:ok, boolean()} | {:error, term()}

  @callback delete_customer(String.t()) :: :ok | {:error, term()}

  @callback has_active_entitlement(
              client_or_app_user_id(),
              String.t(),
              entitlement_or_options()
            ) ::
              {:ok, boolean()} | {:error, term()}

  @callback delete_customer(client_or_app_user_id(), app_user_id_or_options()) ::
              :ok | {:error, term()}

  @optional_callbacks has_active_entitlement: 3, delete_customer: 2
end
