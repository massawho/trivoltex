defmodule TrivoltexWeb.ReadingController do
  use TrivoltexWeb, :controller

  def create(conn, params) do
    device_ref = Map.get(params, "id")
    sanitized_attrs = Map.drop(params, ["id", :id])

    case Trivoltex.Energy.create_reading(device_ref, sanitized_attrs) do
      {:ok, _reading} ->
        conn
        |> put_status(:created)
        |> text("OK")

      {:error, %Ecto.Changeset{}} ->
        conn
        |> put_status(:unprocessable_entity)
        |> text("invalid_reading")

      {:error, error} ->
        conn
        |> put_status(:unprocessable_entity)
        |> text(error)
    end
  end
end
