defmodule Trivoltex.Repo.Migrations.CreateAppSettings do
  use Ecto.Migration

  def change do
    create table(:app_settings, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :singleton, :boolean, null: false, default: true
      add :currency, :string, size: 3, null: false, default: "BRL"
      add :import_rate, :decimal, precision: 10, scale: 4, null: false, default: 1.1719
      add :export_rate, :decimal, precision: 10, scale: 4
      add :billing_cycle_day, :integer, null: false, default: 1
      add :pf_threshold, :float, null: false, default: 0.92
      add :nominal_voltage_v, :integer, null: false, default: 127
      add :inactive_phase_voltage_v, :float, null: false, default: 5.0

      timestamps(type: :utc_datetime)
    end

    create unique_index(:app_settings, [:singleton])
  end
end
