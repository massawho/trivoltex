defmodule TrivoltexWeb.LocaleController do
  use TrivoltexWeb, :controller

  alias TrivoltexWeb.Locale

  def update(conn, %{"locale" => locale_param}) do
    locale = Locale.normalize_locale(locale_param)

    conn
    |> put_session(:locale, locale)
    |> redirect(to: return_path(conn))
  end

  defp return_path(conn) do
    with [referer | _] <- get_req_header(conn, "referer"),
         %URI{path: "/" <> _ = path, query: query} <- URI.parse(referer) do
      if is_binary(query) and query != "" do
        "#{path}?#{query}"
      else
        path
      end
    else
      _ -> ~p"/"
    end
  end
end
