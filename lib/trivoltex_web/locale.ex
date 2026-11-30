defmodule TrivoltexWeb.Locale do
  @moduledoc """
  Plug and LiveView `on_mount` hook for managing the active Gettext locale.

  Defaults to `"pt_BR"` when no locale is stored in the session, and falls back
  to `"en"` for unsupported locale values or untranslated strings.
  """

  import Plug.Conn

  @default_locale "pt_BR"
  @fallback_locale "en"
  @supported_locales ~w(pt_BR en)

  def default_locale, do: @default_locale
  def fallback_locale, do: @fallback_locale
  def supported_locales, do: @supported_locales

  @doc """
  Normalizes a locale string to a supported locale.

  - `nil` or empty string -> default locale (`"pt_BR"`)
  - Portuguese variants -> `"pt_BR"`
  - English variants -> `"en"`
  - Any other unsupported value -> fallback locale (`"en"`)
  """
  def normalize_locale(nil), do: @default_locale
  def normalize_locale(""), do: @default_locale

  def normalize_locale(locale) when is_binary(locale) do
    case String.downcase(String.trim(locale)) do
      "pt_br" -> "pt_BR"
      "pt-br" -> "pt_BR"
      "pt" -> "pt_BR"
      "en" -> "en"
      "en-" <> _ -> "en"
      "en_" <> _ -> "en"
      _ -> @fallback_locale
    end
  end

  def normalize_locale(_), do: @fallback_locale

  @doc """
  Formats a Gettext locale code as a BCP 47 HTML `lang` attribute value.
  """
  def html_lang("pt_BR"), do: "pt-BR"
  def html_lang("en"), do: "en"
  def html_lang(_), do: "pt-BR"

  @behaviour Plug

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    locale =
      conn
      |> get_session(:locale)
      |> normalize_locale()

    Gettext.put_locale(TrivoltexWeb.Gettext, locale)
    assign(conn, :locale, locale)
  end

  def on_mount(:default, _params, session, socket) do
    locale = normalize_locale(session["locale"])
    Gettext.put_locale(TrivoltexWeb.Gettext, locale)
    {:cont, Phoenix.Component.assign(socket, :locale, locale)}
  end
end
