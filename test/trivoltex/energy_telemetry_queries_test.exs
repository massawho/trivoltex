defmodule Trivoltex.EnergyTelemetryQueriesTest do
  use Trivoltex.DataCase, async: true

  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Repo

  defp insert_reading!(device, inserted_at, attrs) do
    %Reading{device_id: device.id, inserted_at: DateTime.truncate(inserted_at, :second)}
    |> Reading.changeset(attrs)
    |> Repo.insert!()
  end

  describe "PubSub broadcast on create_reading/2" do
    test "broadcasts {:new_reading, reading} on readings:new" do
      device = device_fixture(%{ref: "pubsub-meter-01"})
      :ok = Energy.subscribe_readings()

      {:ok, reading} = Energy.create_reading(device.ref, %{pt: 320.5, uarms: 220.0})
      reading_id = reading.id

      assert_receive {:new_reading, %{id: ^reading_id} = received}
      assert received.device_id == device.id
      assert received.pt == 320.5
    end
  end

  describe "scalable device search and safe lookup" do
    test "search_devices/2 filters by name or ref and enforces bounded limit" do
      for idx <- 1..60 do
        padded = String.pad_leading(Integer.to_string(idx), 3, "0")
        device_fixture(%{name: "Substation Feeder #{padded}", ref: "FDR-#{padded}"})
      end

      assert Energy.count_devices() == 60
      assert length(Energy.search_devices("", limit: 25)) == 25
      assert length(Energy.search_devices("", limit: 50)) == 50

      matches = Energy.search_devices("FDR-042")
      assert [%{ref: "FDR-042"}] = matches
      assert Energy.count_devices("FDR-042") == 1
    end

    test "get_device/1 safely returns nil on invalid UUID or missing ID" do
      assert Energy.get_device("not-a-valid-uuid") == nil
      assert Energy.get_device(Uniq.UUID.uuid7()) == nil
      assert Energy.get_device(nil) == nil
    end
  end

  describe "device reading queries" do
    test "latest_reading_for_device/1 and list_readings_for_device/2 respect order and since window" do
      device = device_fixture(%{ref: "hist-meter"})
      other_device = device_fixture(%{ref: "other-meter"})

      {:ok, r1} = Energy.create_reading(device.ref, %{pt: 100.0})
      {:ok, r2} = Energy.create_reading(device.ref, %{pt: 200.0})
      {:ok, _other} = Energy.create_reading(other_device.ref, %{pt: 999.0})

      latest = Energy.latest_reading_for_device(device.id)
      assert latest.id == r2.id

      history = Energy.list_readings_for_device(device.id)
      assert Enum.map(history, & &1.id) == [r1.id, r2.id]

      future = DateTime.add(DateTime.utc_now(), 3600, :second)
      assert Energy.list_readings_for_device(device.id, since: future) == []
    end

    test "list_telemetry_series/4 uses raw readings <= 2h and SQL AVG buckets for wider spans" do
      device = device_fixture(%{ref: "bucket-meter"})

      # Two readings 20 seconds apart inside the same 1-minute bucket
      insert_reading!(device, ~U[2026-11-30 10:00:10Z], %{pt: 100.0, uarms: 220.0})
      insert_reading!(device, ~U[2026-11-30 10:00:30Z], %{pt: 200.0, uarms: 222.0})
      # Third reading 2 minutes later (same 5-minute bucket 10:00-10:05)
      insert_reading!(device, ~U[2026-11-30 10:02:15Z], %{pt: 300.0, uarms: 224.0})

      # 1h window (<= 2h) -> raw, all 3 individual points returned
      raw_res =
        Energy.list_telemetry_series(
          device.id,
          ~U[2026-11-30 09:30:00Z],
          ~U[2026-11-30 10:30:00Z]
        )

      assert raw_res.bucket_spec.mode == :raw
      assert length(raw_res.points) == 3
      assert Enum.map(raw_res.points, & &1.pt) == [100.0, 200.0, 300.0]

      # 6h window (> 2h and <= 12h) -> 1-minute AVG buckets -> 2 buckets (150.0 and 300.0)
      avg_1m =
        Energy.list_telemetry_series(
          device.id,
          ~U[2026-11-30 05:00:00Z],
          ~U[2026-11-30 11:00:00Z]
        )

      assert avg_1m.bucket_spec.bucket_seconds == 60
      assert length(avg_1m.points) == 2
      assert Enum.map(avg_1m.points, & &1.pt) == [150.0, 300.0]
      assert Enum.map(avg_1m.points, & &1.uarms) == [221.0, 224.0]

      # 24h window (> 12h and <= 48h) -> 5-minute AVG buckets -> all 3 collapse into 1 bucket (200.0)
      avg_5m =
        Energy.list_telemetry_series(
          device.id,
          ~U[2026-11-29 11:00:00Z],
          ~U[2026-11-30 11:00:00Z]
        )

      assert avg_5m.bucket_spec.bucket_seconds == 300
      assert [%{pt: 200.0, uarms: 222.0}] = avg_5m.points
    end
  end
end
