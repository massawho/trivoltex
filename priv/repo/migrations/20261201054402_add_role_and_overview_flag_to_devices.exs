defmodule Trivoltex.Repo.Migrations.AddRoleAndOverviewFlagToDevices do
  use Ecto.Migration

  def change do
    alter table(:devices) do
      add :role, :string, null: false, default: "auto"
      add :include_in_overview, :boolean, null: false, default: true
    end

    create index(:devices, [:include_in_overview])
  end
end
