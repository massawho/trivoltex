defmodule TrivoltexWeb.ExportControllerTest do
  use TrivoltexWeb.ConnCase, async: true

  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy.Reading
  alias Trivoltex.Repo

  defp insert_reading!(device, attrs, inserted_at) do
    %Reading{device_id: device.id, inserted_at: inserted_at}
    |> Reading.changeset(attrs)
    |> Repo.insert!()
  end

  describe "GET /exports/readings.csv" do
    test "streams raw readings for overview scope, omits excluded meters and empty columns", %{
      conn: conn
    } do
      included =
        device_fixture(%{
          name: "=Main Grid",
          ref: "SM-GRID-01",
          role: :bidirectional,
          include_in_overview: true
        })

      excluded =
        device_fixture(%{
          name: "Unused RIG",
          ref: "SM-RIG-99",
          role: :consumption,
          include_in_overview: false
        })

      # 2026-11-30 15:00:00 UTC == 2026-11-30 12:00:00 America/Sao_Paulo (-03:00)
      insert_reading!(
        included,
        %{pt: -4250.5, pa: -1400.0, uarms: 127.4, ept_g: 100.5, ept_c: 42.25},
        ~U[2026-11-30 15:00:00Z]
      )

      insert_reading!(
        excluded,
        %{pt: 110.0, tpsd: 41.2, ept: 12.0},
        ~U[2026-11-30 15:05:00Z]
      )

      # Outside day window
      insert_reading!(
        included,
        %{pt: 900.0, ept_c: 43.0},
        ~U[2026-12-01 05:00:00Z]
      )

      conn =
        get(conn, ~p"/exports/readings.csv?scope=overview&date=2026-11-30&tz=America/Sao_Paulo")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") == ["text/csv; charset=utf-8"]
      [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ ~s(attachment; filename="trivoltex-overview-2026-11-30.csv")

      lines = String.split(conn.resp_body, "\r\n", trim: true)
      assert length(lines) == 2

      [header, row] = lines
      cols = String.split(header, ",")
      assert "timestamp_utc" in cols
      assert "timestamp_local" in cols
      assert "pt" in cols
      assert "ept_g" in cols
      assert "ept_c" in cols
      # Column only populated on excluded device must not appear
      refute "tpsd" in cols
      refute "ept" in cols

      # Local timezone conversion + formula neutralization on name + negative float preserved
      assert row =~
               "2026-11-30T15:00:00Z,2026-11-30 12:00:00,America/Sao_Paulo,'=Main Grid,SM-GRID-01,bidirectional"

      assert row =~ "-4250.5"
      refute conn.resp_body =~ "SM-RIG-99"
    end

    test "scopes cleanly to a single device_id and custom UTC window", %{conn: conn} do
      dev =
        device_fixture(%{
          name: "Subpanel Rig",
          ref: "SM-31W",
          role: :consumption,
          include_in_overview: false
        })

      insert_reading!(dev, %{pt: 150.25, uarms: 221.1, ept: 88.5}, ~U[2026-11-30 10:15:00Z])
      insert_reading!(dev, %{pt: 155.75, uarms: 220.9, ept: 88.6}, ~U[2026-11-30 10:30:00Z])

      conn =
        get(
          conn,
          ~p"/exports/readings.csv?device_id=#{dev.id}&from=2026-11-30T10:00:00Z&to=2026-11-30T11:00:00Z&tz=UTC"
        )

      assert conn.status == 200
      [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "trivoltex-sm-31w-"

      lines = String.split(conn.resp_body, "\r\n", trim: true)
      assert length(lines) == 3
      assert Enum.at(lines, 1) =~ "150.25"
      assert Enum.at(lines, 2) =~ "155.75"
    end

    test "returns header-only CSV when no readings exist in the period", %{conn: conn} do
      dev = device_fixture(%{name: "Quiet Meter", ref: "SM-EMPTY"})

      conn =
        get(
          conn,
          ~p"/exports/readings.csv?device_id=#{dev.id}&date=2025-01-01&tz=UTC"
        )

      assert conn.status == 200
      lines = String.split(conn.resp_body, "\r\n", trim: true)

      assert lines == [
               "timestamp_utc,timestamp_local,timezone,device_name,device_ref,device_role"
             ]
    end

    test "returns 404 when device_id does not exist or is invalid", %{conn: conn} do
      conn1 = get(conn, ~p"/exports/readings.csv?device_id=not-a-uuid")
      assert conn1.status == 404

      conn2 = get(conn, ~p"/exports/readings.csv?device_id=#{Ecto.UUID.generate()}")
      assert conn2.status == 404
    end
  end
end
