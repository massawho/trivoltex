defmodule Trivoltex.Energy.TimeRangeTest do
  use Trivoltex.DataCase, async: true

  alias Trivoltex.Energy.TimeRange

  describe "adaptive SQL bucket_spec/2" do
    test "selects raw, 1m, 5m, 30m, and 2h buckets at exact threshold boundaries" do
      base = ~U[2026-11-30 12:00:00Z]

      # <= 2 hours -> raw
      assert %{mode: :raw, bucket_seconds: 0, label: "Raw"} =
               TimeRange.bucket_spec(base, DateTime.add(base, 900, :second))

      assert %{mode: :raw, bucket_seconds: 0, label: "Raw"} =
               TimeRange.bucket_spec(base, DateTime.add(base, 2 * 3_600, :second))

      # > 2 hours and <= 12 hours -> 1-minute AVG
      assert %{mode: :avg, bucket_seconds: 60, label: "1m avg"} =
               TimeRange.bucket_spec(base, DateTime.add(base, 2 * 3_600 + 1, :second))

      assert %{mode: :avg, bucket_seconds: 60, label: "1m avg"} =
               TimeRange.bucket_spec(base, DateTime.add(base, 12 * 3_600, :second))

      # > 12 hours and <= 48 hours -> 5-minute AVG
      assert %{mode: :avg, bucket_seconds: 300, label: "5m avg"} =
               TimeRange.bucket_spec(base, DateTime.add(base, 12 * 3_600 + 1, :second))

      assert %{mode: :avg, bucket_seconds: 300, label: "5m avg"} =
               TimeRange.bucket_spec(base, DateTime.add(base, 48 * 3_600, :second))

      # > 48 hours and <= 14 days -> 30-minute AVG
      assert %{mode: :avg, bucket_seconds: 1_800, label: "30m avg"} =
               TimeRange.bucket_spec(base, DateTime.add(base, 48 * 3_600 + 1, :second))

      assert %{mode: :avg, bucket_seconds: 1_800, label: "30m avg"} =
               TimeRange.bucket_spec(base, DateTime.add(base, 14 * 86_400, :second))

      # > 14 days -> 2-hour AVG
      assert %{mode: :avg, bucket_seconds: 7_200, label: "2h avg"} =
               TimeRange.bucket_spec(base, DateTime.add(base, 14 * 86_400 + 1, :second))
    end
  end

  describe "energy_granularity/2" do
    test "groups hourly when <= 48 hours and daily when > 48 hours" do
      base = ~U[2026-11-30 00:00:00Z]

      assert TimeRange.energy_granularity(base, DateTime.add(base, 3_600, :second)) == :hourly

      assert TimeRange.energy_granularity(base, DateTime.add(base, 48 * 3_600, :second)) ==
               :hourly

      assert TimeRange.energy_granularity(base, DateTime.add(base, 48 * 3_600 + 1, :second)) ==
               :daily

      assert TimeRange.energy_granularity(base, DateTime.add(base, 7 * 86_400, :second)) == :daily
    end
  end

  describe "from_params/2 and to_query_params/1" do
    test "parses custom ISO ranges, dates, relative presets, legacy windows, and defaults" do
      now = ~U[2026-11-30 15:00:00Z]

      {custom, true} =
        TimeRange.from_params(
          %{"from" => "2026-11-30T10:00:00Z", "to" => "2026-11-30T11:30:00Z"},
          timezone: "UTC",
          now: now
        )

      assert custom.mode == :custom
      assert custom.pinned?
      assert custom.from_utc == ~U[2026-11-30 10:00:00Z]
      assert custom.to_utc == ~U[2026-11-30 11:30:00Z]

      assert TimeRange.to_query_params(custom) == [
               from: "2026-11-30T10:00:00Z",
               to: "2026-11-30T11:30:00Z"
             ]

      {preset_7d, true} =
        TimeRange.from_params(%{"range" => "7d"}, timezone: "UTC", now: now)

      assert preset_7d.mode == :preset
      assert preset_7d.preset == "7d"
      refute preset_7d.pinned?
      assert TimeRange.to_query_params(preset_7d) == [range: "7d"]

      # Legacy ?window=6h still resolves cleanly
      {legacy, false} =
        TimeRange.from_params(%{"window" => "6h"}, timezone: "UTC", now: now)

      assert legacy.mode == :preset
      assert legacy.preset == "6h"

      # Invalid from >= to falls back to default preset
      {fallback, false} =
        TimeRange.from_params(
          %{"from" => "2026-11-30T12:00:00Z", "to" => "2026-11-30T10:00:00Z"},
          default_preset: "1h",
          timezone: "UTC",
          now: now
        )

      assert fallback.mode == :preset
      assert fallback.preset == "1h"
    end
  end

  describe "parse_local_range/3" do
    test "converts local YYYY-MM-DD HH:mm strings in IANA timezone to UTC and validates order" do
      # America/Sao_Paulo is UTC-3 on 2026-11-30
      assert {:ok, ~U[2026-11-30 13:00:00Z], ~U[2026-11-30 15:30:00Z]} =
               TimeRange.parse_local_range(
                 "2026-11-30 10:00",
                 "2026-11-30 12:30",
                 "America/Sao_Paulo"
               )

      assert {:error, :empty} = TimeRange.parse_local_range("", "2026-11-30 12:30", "UTC")
      assert {:error, :empty} = TimeRange.parse_local_range("2026-11-30 10:00", "  ", "UTC")

      assert {:error, :invalid_from} =
               TimeRange.parse_local_range("not-a-date", "2026-11-30 12:30", "UTC")

      assert {:error, :invalid_to} =
               TimeRange.parse_local_range("2026-11-30 10:00", "2026-99-99 12:30", "UTC")

      assert {:error, :invalid_order} =
               TimeRange.parse_local_range("2026-11-30 12:30", "2026-11-30 12:30", "UTC")

      assert {:error, :invalid_order} =
               TimeRange.parse_local_range("2026-11-30 14:00", "2026-11-30 12:30", "UTC")
    end
  end

  describe "range_label formatting" do
    test "uses DD/MM HH:MM for multi-day ranges" do
      now = ~U[2026-11-30 15:00:00Z]

      {range, true} =
        TimeRange.from_params(
          %{"from" => "2026-11-05T08:15:00Z", "to" => "2026-11-30T14:45:00Z"},
          timezone: "UTC",
          now: now
        )

      assert range.range_label == "05/11 08:15 – 30/11 14:45"
    end
  end
end
