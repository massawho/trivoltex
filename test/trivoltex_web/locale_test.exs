defmodule TrivoltexWeb.LocaleTest do
  use TrivoltexWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias TrivoltexWeb.Locale

  describe "Locale.normalize_locale/1" do
    test "defaults nil and empty string to pt_BR" do
      assert Locale.normalize_locale(nil) == "pt_BR"
      assert Locale.normalize_locale("") == "pt_BR"
    end

    test "normalizes Portuguese and English variants" do
      assert Locale.normalize_locale("pt_BR") == "pt_BR"
      assert Locale.normalize_locale("pt-BR") == "pt_BR"
      assert Locale.normalize_locale("pt") == "pt_BR"
      assert Locale.normalize_locale("en") == "en"
      assert Locale.normalize_locale("en-US") == "en"
    end

    test "falls back to en for unsupported locales" do
      assert Locale.normalize_locale("fr") == "en"
      assert Locale.normalize_locale("es_MX") == "en"
    end
  end

  describe "default locale and language switcher" do
    test "defaults to pt_BR on initial page load with html lang=\"pt-BR\"", %{conn: conn} do
      conn = get(conn, ~p"/")
      html = html_response(conn, 200)
      doc = LazyHTML.from_document(html)

      assert LazyHTML.attribute(LazyHTML.query(doc, "html"), "lang") == ["pt-BR"]
      assert conn.assigns.locale == "pt_BR"
    end

    test "renders the language switcher in LiveView and switches locale via POST /locale/:locale",
         %{conn: conn} do
      {:ok, view, pt_html} = live(conn, ~p"/")

      assert has_element?(view, "#locale-switcher")
      assert has_element?(view, "#locale-switch-pt_BR[aria-current='true']")
      assert has_element?(view, "#locale-switch-en[aria-current='false']")
      assert pt_html =~ "Telemetria"
      assert pt_html =~ "Nenhum medidor de energia cadastrado"

      # Switch to EN while preserving referer path & query params
      conn =
        conn
        |> put_req_header("referer", "http://localhost:4000/?window=6h")
        |> post(~p"/locale/en")

      assert redirected_to(conn) == "/?window=6h"
      assert get_session(conn, :locale) == "en"

      conn = get(conn, ~p"/")
      doc = LazyHTML.from_document(html_response(conn, 200))
      assert LazyHTML.attribute(LazyHTML.query(doc, "html"), "lang") == ["en"]

      {:ok, en_view, en_html} = live(conn, ~p"/")
      assert has_element?(en_view, "#locale-switch-en[aria-current='true']")
      assert has_element?(en_view, "#locale-switch-pt_BR[aria-current='false']")
      assert en_html =~ "Telemetry"
      assert en_html =~ "No energy meters registered"

      # Switch back to PT-BR
      conn = post(conn, ~p"/locale/pt_BR")
      assert redirected_to(conn) == "/"
      assert get_session(conn, :locale) == "pt_BR"
    end

    test "falls back to en when an unsupported locale is requested", %{conn: conn} do
      conn = post(conn, ~p"/locale/de")
      assert redirected_to(conn) == "/"
      assert get_session(conn, :locale) == "en"
    end
  end
end
