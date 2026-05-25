if Code.ensure_loaded?(Ecto.Query) do
  defmodule RevenueCat.Webhook.Lock do
    @moduledoc false

    import Ecto.Query, only: [from: 2]

    def lock_event(repo, schema, id) do
      from(event in schema, where: field(event, :id) == ^id, lock: "FOR UPDATE")
      |> repo.one!()
    end
  end
else
  defmodule RevenueCat.Webhook.Lock do
    @moduledoc false

    @ecto_unavailable_message "RevenueCat.Webhook default lock requires Ecto.Query; pass :lock_event_fun when Ecto is unavailable"

    def lock_event(_repo, _schema, _id) do
      raise RuntimeError, @ecto_unavailable_message
    end
  end
end
