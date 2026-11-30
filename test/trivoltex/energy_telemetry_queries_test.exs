defmodule Trivoltex.EnergyTelemetryQueriesTest do
  use Trivoltex.DataCase, async: true

  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy

  describe "PubSub broadcast on create_reading/2" do
    test "broadcasts {:new_reading, reading} on readings:new" do
      device = device_fixture(%{ref: "pubsub-meter-01"})
      :ok = Energy.subscribe_readings()

      {:ok, reading} = Energy.create_reading(device.ref, %{pt: 320.5, uarms: 220.0})

      assert_receive {:new_reading, received}
      assert received.id == reading.id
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
  end
end
