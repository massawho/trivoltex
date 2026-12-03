defmodule Trivoltex.Energy.Device do
  use Ecto.Schema
  import Ecto.Changeset

  @roles [:auto, :bidirectional, :generation, :consumption]

  @primary_key {:id, Uniq.UUID, autogenerate: true, version: 7}
  @foreign_key_type :binary_id
  schema "devices" do
    field :ref, :string
    field :name, :string
    field :description, :string
    field :role, Ecto.Enum, values: @roles, default: :auto
    field :include_in_overview, :boolean, default: true

    belongs_to :parent_device, __MODULE__
    has_many :submeters, __MODULE__, foreign_key: :parent_device_id

    timestamps(type: :utc_datetime)
  end

  def roles, do: @roles

  @doc """
  Parses a raw SQL role string or atom safely into one of `#{inspect(@roles)}`.
  """
  def normalize_role(role) when role in @roles, do: role
  def normalize_role("bidirectional"), do: :bidirectional
  def normalize_role("generation"), do: :generation
  def normalize_role("consumption"), do: :consumption
  def normalize_role(_), do: :auto

  @doc """
  Resolves the effective electrical role (`:bidirectional | :generation | :consumption`)
  from an explicit device `role` (or `%Device{}`), falling back to observed reading
  capabilities when set to `:auto`.
  """
  def resolve_role(%__MODULE__{role: role}, caps), do: resolve_role(role, caps)

  def resolve_role(role, caps) when is_map(caps) do
    case normalize_role(role) do
      :bidirectional ->
        :bidirectional

      :generation ->
        :generation

      :consumption ->
        :consumption

      :auto ->
        if Map.get(caps, :has_ept_g?, false) or Map.get(caps, :has_ept_c?, false) or
             Map.get(caps, :has_phase_gen?, false) do
          :bidirectional
        else
          :consumption
        end
    end
  end

  def resolve_role(role, _caps), do: resolve_role(role, %{})

  @doc """
  Maps a resolved role into the legacy overview mode atom used by summary cards.
  """
  def legacy_mode(:bidirectional), do: :bidirectional
  def legacy_mode(:generation), do: :generation
  def legacy_mode(_), do: :unidirectional

  @doc false
  def changeset(device, attrs) do
    device
    |> cast(attrs, [:ref, :name, :description, :role, :include_in_overview, :parent_device_id])
    |> validate_required([:ref, :name, :role, :include_in_overview])
    |> validate_not_self_parent()
    |> foreign_key_constraint(:parent_device_id)
    |> unique_constraint(:ref)
  end

  defp validate_not_self_parent(changeset) do
    id = get_field(changeset, :id)
    parent_id = get_field(changeset, :parent_device_id)

    if is_binary(id) and is_binary(parent_id) and id == parent_id do
      add_error(changeset, :parent_device_id, "cannot be the device itself")
    else
      changeset
    end
  end
end
