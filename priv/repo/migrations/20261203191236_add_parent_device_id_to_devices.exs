defmodule Trivoltex.Repo.Migrations.AddParentDeviceIdToDevices do
  use Ecto.Migration

  def change do
    alter table(:devices) do
      add :parent_device_id, references(:devices, type: :binary_id, on_delete: :nilify_all)
    end

    create index(:devices, [:parent_device_id])
  end
end
