defmodule TrivoltexWeb.EndpointTest do
  use TrivoltexWeb.ConnCase, async: false

  setup do
    original = Application.get_env(:trivoltex, :force_ssl)

    on_exit(fn ->
      if is_nil(original) do
        Application.delete_env(:trivoltex, :force_ssl)
      else
        Application.put_env(:trivoltex, :force_ssl, original)
      end
    end)

    :ok
  end

  test "serves plain HTTP when :force_ssl is disabled", %{conn: conn} do
    Application.put_env(:trivoltex, :force_ssl, false)

    conn =
      conn
      |> Map.put(:host, "trivoltex.lan")
      |> get(~p"/")

    assert html_response(conn, 200)
  end

  test "redirects HTTP to HTTPS when :force_ssl is enabled", %{conn: conn} do
    Application.put_env(:trivoltex, :force_ssl, true)

    conn =
      conn
      |> Map.put(:host, "trivoltex.lan")
      |> get(~p"/")

    assert conn.status == 301
    assert redirected_to(conn, 301) == "https://localhost/"
  end
end
