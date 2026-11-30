defmodule TrivoltexWeb.PageControllerTest do
  use TrivoltexWeb.ConnCase

  test "GET / renders the telemetry dashboard", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert html_response(conn, 200) =~ "Trivoltex"
  end
end
