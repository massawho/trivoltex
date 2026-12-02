defmodule TrivoltexWeb.ExportController do
  use TrivoltexWeb, :controller

  alias Trivoltex.Energy
  alias Trivoltex.Energy.CsvExport
  alias Trivoltex.Energy.TimeRange

  @doc """
  Streams raw `readings` rows for the requested `%TimeRange{}` and scope as RFC 4180 CSV.

  Supported query params:
  - Time range: `from`+`to`, `date`, or `range` (`15m`, `1h`, `6h`, `24h`, `today`, `7d`)
  - `tz`: IANA timezone name (defaults to `America/Sao_Paulo`)
  - `device_id`: optional single meter UUID (used by `DashboardLive`)
  - `scope`: `"overview"` to restrict to `include_in_overview = true` meters (used by `OverviewLive`)
  """
  def readings(conn, params) do
    tz = TimeRange.normalize_timezone(params["tz"])
    scope = if params["scope"] == "overview", do: :overview, else: :all
    default_preset = if scope == :overview, do: "today", else: "1h"

    {time_range, _canonical?} =
      TimeRange.from_params(params,
        default_preset: default_preset,
        timezone: tz,
        today_full_day?: scope == :overview
      )

    case resolve_device_scope(params["device_id"]) do
      {:error, :not_found} ->
        send_resp(conn, 404, "Meter not found")

      {:ok, device} ->
        export_opts =
          [scope: scope]
          |> maybe_put_device(device)

        filename = CsvExport.filename(time_range, export_opts)

        conn =
          conn
          |> put_resp_content_type("text/csv", "utf-8")
          |> put_resp_header("content-disposition", ~s(attachment; filename="#{filename}"))
          |> put_resp_header("cache-control", "no-store")
          |> send_chunked(200)

        # Stream directly without spawning an auxiliary process.
        CsvExport.stream_readings_csv(time_range, export_opts, conn, fn iodata, acc_conn ->
          case chunk(acc_conn, iodata) do
            {:ok, next_conn} -> {:cont, next_conn}
            {:error, _reason} -> {:halt, acc_conn}
          end
        end)
    end
  end

  defp resolve_device_scope(nil), do: {:ok, nil}
  defp resolve_device_scope(""), do: {:ok, nil}

  defp resolve_device_scope(device_id) when is_binary(device_id) do
    case Ecto.UUID.cast(device_id) do
      {:ok, valid_uuid} ->
        case Energy.get_device(valid_uuid) do
          nil -> {:error, :not_found}
          device -> {:ok, device}
        end

      :error ->
        {:error, :not_found}
    end
  end

  defp maybe_put_device(opts, nil), do: opts

  defp maybe_put_device(opts, device) do
    opts
    |> Keyword.put(:device, device)
    |> Keyword.put(:device_id, device.id)
  end
end
