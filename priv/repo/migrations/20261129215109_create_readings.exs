defmodule Trivoltex.Repo.Migrations.CreateReadings do
  use Ecto.Migration

  def change do
    create table(:readings, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :device_id, references(:devices, on_delete: :nothing, type: :binary_id)
      add :pa, :float
      add :pb, :float
      add :pc, :float
      add :pt, :float
      add :qa, :float
      add :qb, :float
      add :qc, :float
      add :qt, :float
      add :sa, :float
      add :sb, :float
      add :sc, :float
      add :st, :float
      add :uarms, :float
      add :ubrms, :float
      add :ucrms, :float
      add :iarms, :float
      add :ibrms, :float
      add :icrms, :float
      add :itrms, :float
      add :pfa, :float
      add :pfb, :float
      add :pfc, :float
      add :pft, :float
      add :pga, :float
      add :pgb, :float
      add :pgc, :float
      add :freq, :float
      add :epa, :float
      add :epb, :float
      add :epc, :float
      add :ept, :float
      add :eqa, :float
      add :eqb, :float
      add :eqc, :float
      add :eqt, :float
      add :yuaub, :float
      add :yuauc, :float
      add :yubuc, :float
      add :tpsd, :float
      add :ept_g, :float
      add :ept_c, :float

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:readings, [:device_id])
  end
end
