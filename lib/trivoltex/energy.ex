defmodule Trivoltex.Energy do
  @moduledoc """
  The Energy context.
  """

  import Ecto.Query, warn: false
  alias Trivoltex.Repo

  alias Trivoltex.Energy.Device
  alias Trivoltex.Energy.Reading

  @readings_topic "readings:new"
  @default_device_limit 50
  @default_reading_limit 360

  @doc """
  Returns the PubSub topic used for newly ingested readings.
  """
  def readings_topic, do: @readings_topic

  @doc """
  Subscribes the calling process to real-time reading broadcasts.
  """
  def subscribe_readings do
    Phoenix.PubSub.subscribe(Trivoltex.PubSub, @readings_topic)
  end

  @doc """
  Unsubscribes the calling process from real-time reading broadcasts.
  """
  def unsubscribe_readings do
    Phoenix.PubSub.unsubscribe(Trivoltex.PubSub, @readings_topic)
  end

  @doc """
  Loads the wiring-agnostic daily overview analytics for `date` across all active meters.
  """
  def daily_overview(%Date{} = date, opts \\ []) do
    Trivoltex.Energy.DailyOverview.load(date, opts)
  end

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
  Returns a bounded, alphabetically sorted list of devices filtered by `query`
  against `name` and `ref`.
  """
  def search_devices(query \\ "", opts \\ []) do
    limit = Keyword.get(opts, :limit, @default_device_limit)
    offset = Keyword.get(opts, :offset, 0)

    Device
    |> filter_devices_query(query)
    |> order_by([d], asc: d.name, asc: d.ref, asc: d.id)
    |> limit(^limit)
    |> offset(^offset)
    |> Repo.all()
  end

  @doc """
  Counts devices matching an optional search `query`.
  """
  def count_devices(query \\ "") do
    Device
    |> filter_devices_query(query)
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Returns the first device ordered alphabetically, or `nil` when none exist.
  """
  def first_device do
    Device
    |> order_by([d], asc: d.name, asc: d.ref, asc: d.id)
    |> limit(1)
    |> Repo.one()
  end

  @doc """
  Safely fetches a device by UUID `id`, returning `nil` for invalid or unknown IDs.
  """
  def get_device(id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Repo.get(Device, uuid)
      :error -> nil
    end
  end

  def get_device(_), do: nil

  defp filter_devices_query(base_query, query) when is_binary(query) do
    trimmed = String.trim(query)

    if trimmed == "" do
      base_query
    else
      escaped =
        trimmed
        |> String.replace("\\", "\\\\")
        |> String.replace("%", "\\%")
        |> String.replace("_", "\\_")

      pattern = "%#{escaped}%"
      from d in base_query, where: ilike(d.name, ^pattern) or ilike(d.ref, ^pattern)
    end
  end

  defp filter_devices_query(base_query, _), do: base_query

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
  Returns the most recent reading for `device_id`, or `nil` if none exist.
  """
  def latest_reading_for_device(device_id) when is_binary(device_id) do
    from(r in Reading,
      where: r.device_id == ^device_id,
      order_by: [desc: r.inserted_at, desc: r.id],
      limit: 1
    )
    |> Repo.one()
  end

  @doc """
  Returns chronological readings for `device_id`, optionally bounded by `:since`
  and `:limit`.
  """
  def list_readings_for_device(device_id, opts \\ []) when is_binary(device_id) do
    since = Keyword.get(opts, :since)
    limit = Keyword.get(opts, :limit, @default_reading_limit)

    base =
      from(r in Reading,
        where: r.device_id == ^device_id,
        order_by: [desc: r.inserted_at, desc: r.id],
        limit: ^limit
      )

    query =
      case since do
        %DateTime{} = dt -> from(r in base, where: r.inserted_at >= ^dt)
        _ -> base
      end

    query
    |> Repo.all()
    |> Enum.reverse()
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
  Creates a reading associated with `device_ref` from raw meter attributes and
  broadcasts `{:new_reading, reading}` on `"readings:new"`.

  ## Examples

      iex> create_reading("device-1", %{field: value})
      {:ok, %Reading{}}

      iex> create_reading("device-1", %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_reading(device_ref, attrs) do
    with {:ok, parsed_device_ref} <- parse_external_id(device_ref),
         %Device{id: device_id} <- Repo.get_by(Device, ref: parsed_device_ref),
         {:ok, %Reading{} = reading} <-
           %Reading{device_id: device_id}
           |> Reading.changeset(attrs)
           |> Repo.insert() do
      Phoenix.PubSub.broadcast(Trivoltex.PubSub, @readings_topic, {:new_reading, reading})
      {:ok, reading}
    else
      :error ->
        {:error, :invalid_device_id}

      nil ->
        {:error, :device_not_found}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, changeset}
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
