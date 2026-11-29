defmodule Trivoltex.Energy.Device do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Uniq.UUID, autogenerate: true, version: 7}
  @foreign_key_type :binary_id
  schema "devices" do
    field :ref, :string
    field :name, :string
    field :description, :string

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(device, attrs) do
    device
    |> cast(attrs, [:ref, :name, :description])
    |> validate_required([:ref, :name])
    |> unique_constraint(:ref)
  end
end
