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

  test "serves undigested and digested favicon assets", %{conn: conn} do
    assert get(conn, ~p"/favicon.svg").status == 200
    assert get(conn, ~p"/favicon.ico").status == 200

    static_dir = Application.app_dir(:trivoltex, "priv/static")
    digested_svg = Path.join(static_dir, "favicon-deadbeef.svg")
    digested_ico = Path.join(static_dir, "favicon-deadbeef.ico")

    File.cp!(Path.join(static_dir, "favicon.svg"), digested_svg)
    File.cp!(Path.join(static_dir, "favicon.ico"), digested_ico)

    on_exit(fn ->
      File.rm(digested_svg)
      File.rm(digested_ico)
    end)

    svg_conn = get(conn, "/favicon-deadbeef.svg")
    assert svg_conn.status == 200
    assert get_resp_header(svg_conn, "content-type") == ["image/svg+xml"]

    ico_conn = get(conn, "/favicon-deadbeef.ico")
    assert ico_conn.status == 200
  end
end
