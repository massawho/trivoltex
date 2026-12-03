defmodule TrivoltexWeb.ChartInspectorAndExportLiveTest do
  use TrivoltexWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy.Reading
  alias Trivoltex.Repo

  defp insert_reading!(device, attrs, inserted_at) do
    %Reading{device_id: device.id, inserted_at: inserted_at}
    |> Reading.changeset(attrs)
    |> Repo.insert!()
  end

  describe "OverviewLive export CSV and chart inspector" do
    test "renders export CSV link and inspects datapoints on all four charts", %{conn: conn} do
      bidir =
        device_fixture(%{
          name: "Casa Principal",
          ref: "SM-3W-BID",
          role: :bidirectional,
          include_in_overview: true
        })

      insert_reading!(
        bidir,
        %{
          pt: 820.0,
          pa: 310.0,
          pb: 260.0,
          pc: 250.0,
          qt: 120.0,
          uarms: 127.0,
          ubrms: 126.8,
          ucrms: 127.2,
          ept_g: 50.0,
          ept_c: 10.0
        },
        ~U[2026-11-30 06:00:00Z]
      )

      insert_reading!(
        bidir,
        %{
          pt: -3200.0,
          pa: -1100.0,
          pb: -1050.0,
          pc: -1050.0,
          qt: -410.0,
          uarms: 128.5,
          ubrms: 128.2,
          ucrms: 128.0,
          ept_g: 54.5,
          ept_c: 10.8
        },
        ~U[2026-11-30 15:00:00Z]
      )

      {:ok, view, _html} = live(conn, ~p"/?date=2026-11-30")

      assert has_element?(view, "#overview-export-csv-btn[href*='/exports/readings.csv']")
      assert has_element?(view, "#inspect-overview-consumption-chart")
      assert has_element?(view, "#inspect-overview-gen-vs-con-chart")
      assert has_element?(view, "#inspect-overview-generation-power-chart")
      assert has_element?(view, "#inspect-daily-power-chart")

      # Open Chart 1 inspector
      view |> element("#inspect-overview-consumption-chart") |> render_click()
      assert has_element?(view, "#chart-inspector-drawer")
      assert has_element?(view, "#inspector-var-pt")
      assert has_element?(view, "#inspector-var-pa")
      assert has_element?(view, "#chart-inspector-export-csv")

      # Switch to Datapoints tab
      view |> element("#chart-inspector-tab-samples") |> render_click()
      assert has_element?(view, "#chart-inspector-samples-table")

      # Switch to Chart 2 inspector
      view |> element("#inspect-overview-gen-vs-con-chart") |> render_click()
      assert has_element?(view, "#inspector-var-ept_g")
      assert has_element?(view, "#inspector-var-ept_c")

      # Switch to Chart 3 inspector
      view |> element("#inspect-overview-generation-power-chart") |> render_click()
      assert has_element?(view, "#inspector-var-pt")
      assert has_element?(view, "#inspector-var-qt")

      # Switch to Power Distribution inspector and close
      view |> element("#inspect-daily-power-chart") |> render_click()
      assert has_element?(view, "#inspector-var-pt")

      view |> element("#chart-inspector-close") |> render_click()
      refute has_element?(view, "#chart-inspector-drawer")
    end
  end

  describe "DashboardLive export CSV and chart inspector" do
    test "renders export CSV link and inspects all telemetry charts including metric switches", %{
      conn: conn
    } do
      dev =
        device_fixture(%{
          name: "Solar Grid Meter",
          ref: "SM-3W-LITE",
          role: :bidirectional
        })

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      insert_reading!(
        dev,
        %{
          pt: -2100.0,
          pa: -700.0,
          pb: -700.0,
          pc: -700.0,
          qt: -180.0,
          uarms: 127.5,
          ubrms: 127.2,
          ucrms: 127.1,
          iarms: 5.6,
          ibrms: 5.5,
          icrms: 5.5,
          pfa: -0.99,
          pfb: -0.99,
          pfc: -0.98,
          pft: -0.99,
          freq: 60.0,
          ept_g: 25.0,
          ept_c: 5.0
        },
        DateTime.add(now, -300, :second)
      )

      insert_reading!(
        dev,
        %{
          pt: -2400.0,
          pa: -800.0,
          pb: -800.0,
          pc: -800.0,
          qt: -210.0,
          uarms: 128.0,
          ubrms: 127.9,
          ucrms: 127.8,
          iarms: 6.3,
          ibrms: 6.2,
          icrms: 6.2,
          pfa: -0.99,
          pfb: -0.99,
          pfc: -0.99,
          pft: -0.99,
          freq: 60.0,
          ept_g: 25.4,
          ept_c: 5.0
        },
        DateTime.add(now, -30, :second)
      )

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{dev.id}&range=1h")

      assert has_element?(
               view,
               "#dashboard-export-csv-btn[href*='/exports/readings.csv'][href*='device_id=#{dev.id}']"
             )

      assert has_element?(view, "#inspect-power-trend-chart")
      assert has_element?(view, "#inspect-voltage-trend-chart")
      assert has_element?(view, "#inspect-device-gen-vs-con-chart")
      assert has_element?(view, "#inspect-device-generation-power-chart")

      # Inspect power trend chart
      view |> element("#inspect-power-trend-chart") |> render_click()
      assert has_element?(view, "#chart-inspector-drawer")
      assert has_element?(view, "#chart-inspector-title", "Potência Ativa")
      assert has_element?(view, "#inspector-var-pt")
      assert has_element?(view, "#inspector-var-pa")

      view |> element("#chart-inspector-tab-samples") |> render_click()
      assert has_element?(view, "#chart-inspector-samples-table")

      # Inspect secondary chart across Voltage -> Current -> PF
      view |> element("#inspect-voltage-trend-chart") |> render_click()
      assert has_element?(view, "#chart-inspector-title", "Tensão Eficaz (RMS)")
      assert has_element?(view, "#inspector-var-uarms")

      view |> element("#chart-metric-current") |> render_click()
      assert has_element?(view, "#inspector-var-iarms")

      view |> element("#chart-metric-pf") |> render_click()
      assert has_element?(view, "#inspector-var-pft")

      # Inspect device energy & generation power charts
      view |> element("#inspect-device-gen-vs-con-chart") |> render_click()
      assert has_element?(view, "#inspector-var-ept_g")

      view |> element("#inspect-device-generation-power-chart") |> render_click()
      assert has_element?(view, "#inspector-var-qt")

      view |> element("#chart-inspector-close") |> render_click()
      refute has_element?(view, "#chart-inspector-drawer")
    end
  end
end
