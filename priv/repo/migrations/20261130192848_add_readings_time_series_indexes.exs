defmodule Trivoltex.Repo.Migrations.AddReadingsTimeSeriesIndexes do
  use Ecto.Migration

  def up do
    # Composite B-tree index covering per-device time-range scans, latest-reading
    # lookups (via backward index scan), period rollups, and device_id-only lookups
    # via leftmost prefix.
    create_if_not_exists index(:readings, [:device_id, :inserted_at])

    # Standalone B-tree index covering cross-device time-range scans in OverviewLive
    # (which filter by inserted_at without device_id).
    create_if_not_exists index(:readings, [:inserted_at])

    # Redundant once [:device_id, :inserted_at] exists; dropping it reduces RAM
    # footprint and write amplification on Raspberry Pi 3.
    drop_if_exists index(:readings, [:device_id])
  end

  def down do
    create_if_not_exists index(:readings, [:device_id])
    drop_if_exists index(:readings, [:inserted_at])
    drop_if_exists index(:readings, [:device_id, :inserted_at])
  end
end
