defmodule Trivoltex.Energy.Reading do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Uniq.UUID, autogenerate: true, version: 7}
  @foreign_key_type :binary_id
  @metric_fields ~w(
    pa pb pc pt
    qa qb qc qt
    sa sb sc st
    uarms ubrms ucrms
    iarms ibrms icrms itrms
    pfa pfb pfc pft
    pga pgb pgc
    freq
    epa epb epc ept
    eqa eqb eqc eqt
    yuaub yuauc yubuc
    tpsd
    ept_g ept_c
  )a

  schema "readings" do
    # Shared across both meters (21 metrics)
    field :pa, :float
    field :pb, :float
    field :pc, :float
    field :pt, :float
    field :qa, :float
    field :qb, :float
    field :qc, :float
    field :qt, :float
    field :uarms, :float
    field :ubrms, :float
    field :ucrms, :float
    field :iarms, :float
    field :ibrms, :float
    field :icrms, :float
    field :pfa, :float
    field :pfb, :float
    field :pfc, :float
    field :pft, :float
    field :freq, :float

    # SM-31W only (19 additional metrics)
    field :sa, :float
    field :sb, :float
    field :sc, :float
    field :st, :float
    field :itrms, :float
    field :pga, :float
    field :pgb, :float
    field :pgc, :float
    field :epa, :float
    field :epb, :float
    field :epc, :float
    field :ept, :float
    field :eqa, :float
    field :eqb, :float
    field :eqc, :float
    field :eqt, :float
    field :yuaub, :float
    field :yuauc, :float
    field :yubuc, :float
    field :tpsd, :float

    # SM-3W Lite Bidirecional only (2 bidirectional energy totals)
    field :ept_g, :float
    field :ept_c, :float

    belongs_to :device, Trivoltex.Energy.Device

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc false
  def changeset(reading, attrs) do
    reading
    |> cast(attrs, @metric_fields)
    |> validate_required([:device_id])
    |> foreign_key_constraint(:device_id)
  end
end
