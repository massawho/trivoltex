defmodule Trivoltex.Energy do
  @moduledoc """
  The Energy context.
  """

  import Ecto.Query, warn: false
  alias Trivoltex.Repo

  alias Trivoltex.Energy.Device

  @doc """
  Returns the list of devices.

  ## Examples

      iex> list_devices()
      [%Device{}, ...]

  """
  def list_devices do
    Repo.all(Device)
  end

  @doc """
  Gets a single device.

  Raises `Ecto.NoResultsError` if the Device does not exist.

  ## Examples

      iex> get_device!(123)
      %Device{}

      iex> get_device!(456)
      ** (Ecto.NoResultsError)

  """
  def get_device!(id), do: Repo.get!(Device, id)

  @doc """
  Creates a device.

  ## Examples

      iex> create_device(%{field: value})
      {:ok, %Device{}}

      iex> create_device(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_device(attrs) do
    %Device{}
    |> Device.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a device.

  ## Examples

      iex> update_device(device, %{field: new_value})
      {:ok, %Device{}}

      iex> update_device(device, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_device(%Device{} = device, attrs) do
    device
    |> Device.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a device.

  ## Examples

      iex> delete_device(device)
      {:ok, %Device{}}

      iex> delete_device(device)
      {:error, %Ecto.Changeset{}}

  """
  def delete_device(%Device{} = device) do
    Repo.delete(device)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking device changes.

  ## Examples

      iex> change_device(device)
      %Ecto.Changeset{data: %Device{}}

  """
  def change_device(%Device{} = device, attrs \\ %{}) do
    Device.changeset(device, attrs)
  end

  alias Trivoltex.Energy.Reading

  @doc """
  Returns the list of readings.

  ## Examples

      iex> list_readings()
      [%Reading{}, ...]

  """
  def list_readings do
    Repo.all(Reading)
  end

  @doc """
  Gets a single reading.

  Raises `Ecto.NoResultsError` if the Reading does not exist.

  ## Examples

      iex> get_reading!(123)
      %Reading{}

      iex> get_reading!(456)
      ** (Ecto.NoResultsError)

  """
  def get_reading!(id), do: Repo.get!(Reading, id)

  @doc """
  Creates a reading associated with `device_ref` from raw meter attributes.

  ## Examples

      iex> create_reading("device-1", %{field: value})
      {:ok, %Reading{}}

      iex> create_reading("device-1", %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_reading(device_ref, attrs) do
    with {:ok, parsed_device_ref} <- parse_external_id(device_ref),
         %Device{id: device_id} <- Repo.get_by(Device, ref: parsed_device_ref) do
      %Reading{device_id: device_id}
      |> Reading.changeset(attrs)
      |> Repo.insert()
    else
      :error ->
        {:error, :invalid_device_id}

      nil ->
        {:error, :device_not_found}
    end
  end

  defp parse_external_id(id) when is_binary(id) do
    if String.trim(id) == "", do: :error, else: {:ok, id}
  end

  defp parse_external_id(id) when is_integer(id), do: {:ok, Integer.to_string(id)}

  defp parse_external_id(_), do: :error

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking reading changes.

  ## Examples

      iex> change_reading(reading)
      %Ecto.Changeset{data: %Reading{}}

  """
  def change_reading(%Reading{} = reading, attrs \\ %{}) do
    Reading.changeset(reading, attrs)
  end
end
