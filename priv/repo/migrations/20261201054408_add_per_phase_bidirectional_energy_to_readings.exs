defmodule Trivoltex.Repo.Migrations.AddPerPhaseBidirectionalEnergyToReadings do
  use Ecto.Migration

  def change do
    alter table(:readings) do
      add :epa_c, :float
      add :epb_c, :float
      add :epc_c, :float
      add :epa_g, :float
      add :epb_g, :float
      add :epc_g, :float
    end
  end
end
