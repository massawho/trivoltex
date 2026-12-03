defmodule Trivoltex.Energy do
  @moduledoc """
  The Energy context.
  """

  import Ecto.Query, warn: false
  alias Trivoltex.Repo

  alias Trivoltex.Energy.Device
  alias Trivoltex.Energy.PeriodRollups
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Energy.Settings
  alias Trivoltex.Energy.TimeRange

  @readings_topic "readings:new"
  @settings_topic "settings:updated"
  @devices_topic "devices:updated"
  @default_device_limit 50
  @default_reading_limit 360

  @doc """
  Returns the PubSub topic used for newly ingested readings.
  """
  def readings_topic, do: @readings_topic

  @doc """
  Returns the PubSub topic used for application settings updates.
  """
  def settings_topic, do: @settings_topic

  @doc """
  Returns the PubSub topic used for device configuration updates.
  """
  def devices_topic, do: @devices_topic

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
  Subscribes the calling process to application settings updates.
  """
  def subscribe_settings do
    Phoenix.PubSub.subscribe(Trivoltex.PubSub, @settings_topic)
  end

  @doc """
  Unsubscribes the calling process from application settings updates.
  """
  def unsubscribe_settings do
    Phoenix.PubSub.unsubscribe(Trivoltex.PubSub, @settings_topic)
  end

  @doc """
  Subscribes the calling process to device configuration updates.
  """
  def subscribe_devices do
    Phoenix.PubSub.subscribe(Trivoltex.PubSub, @devices_topic)
  end

  @doc """
  Unsubscribes the calling process from device configuration updates.
  """
  def unsubscribe_devices do
    Phoenix.PubSub.unsubscribe(Trivoltex.PubSub, @devices_topic)
  end

  @doc """
  Fetches the single-row application settings, auto-creating it with sensible
  defaults on first read.
  """
  def get_settings do
    case Repo.one(from s in Settings, limit: 1) do
      %Settings{} = settings ->
        settings

      nil ->
        %Settings{}
        |> Settings.changeset(%{})
        |> Repo.insert(on_conflict: :nothing, conflict_target: [:singleton])

        Repo.one!(from s in Settings, limit: 1)
    end
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking settings changes.
  """
  def change_settings(%Settings{} = settings, attrs \\ %{}) do
    Settings.changeset(settings, attrs)
  end

  @doc """
  Updates the singleton application settings and broadcasts
  `{:settings_updated, settings}` on `"settings:updated"`.
  """
  def update_settings(attrs) when is_map(attrs) do
    get_settings()
    |> update_settings(attrs)
  end

  def update_settings(%Settings{} = settings, attrs) when is_map(attrs) do
    settings
    |> Settings.changeset(attrs)
    |> Repo.update()
    |> case do
      {:ok, %Settings{} = updated} ->
        Phoenix.PubSub.broadcast(Trivoltex.PubSub, @settings_topic, {:settings_updated, updated})
        {:ok, updated}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Loads Today, This Cycle/Month, and Last Cycle/Month SQL energy deltas (plus
  per-phase Today deltas) for `device_id`.
  """
  def device_period_rollups(device_id, opts \\ []) when is_binary(device_id) do
    PeriodRollups.load(device_id, opts)
  end

  @doc """
  Loads the wiring-agnostic daily overview analytics for `date` across all active meters.
  """
  def daily_overview(%Date{} = date, opts \\ []) do
    Trivoltex.Energy.DailyOverview.load(date, opts)
  end

  @doc """
  Loads the wiring-agnostic range overview analytics across all active meters
  for any `%TimeRange{}` with adaptive SQL bucketing and hourly/daily energy deltas.
  """
  def range_overview(%TimeRange{} = range, opts \\ []) do
    Trivoltex.Energy.DailyOverview.load_range(range, opts)
  end

  @doc """
  Loads aligned generation vs. consumption energy delta (`kWh`) time-series
  for a `%TimeRange{}`, either fleet-wide or scoped to a single `:device_id`.
  """
  def generation_vs_consumption(%TimeRange{} = range, opts \\ []) do
    Trivoltex.Energy.AnalyticsCharts.load_generation_vs_consumption(range, opts)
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
  Returns all devices ordered by name and ref with their `:parent_device` preloaded.
  """
  def list_devices_with_parent do
    Device
    |> order_by([d], asc: d.name, asc: d.ref, asc: d.id)
    |> preload(:parent_device)
    |> Repo.all()
  end

  @doc """
  Returns devices that can safely be selected as an upstream parent meter for
  `exclude_device_id` (excluding the device itself and any of its descendants).
  """
  def list_parent_candidates(exclude_device_id \\ nil) do
    devices =
      Device
      |> order_by([d], asc: d.name, asc: d.ref, asc: d.id)
      |> Repo.all()

    if is_binary(exclude_device_id) do
      excluded = descendant_ids(devices, exclude_device_id)
      Enum.reject(devices, &MapSet.member?(excluded, &1.id))
    else
      devices
    end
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
  Gets a single device with its `:parent_device` preloaded.
  """
  def get_device_with_parent!(id) do
    Device
    |> Repo.get!(id)
    |> Repo.preload(:parent_device)
  end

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
    |> broadcast_device_change()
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
    |> validate_no_parent_cycle()
    |> Repo.update()
    |> broadcast_device_change()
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
    device
    |> Repo.delete()
    |> broadcast_device_change()
  end

  defp broadcast_device_change({:ok, %Device{} = device}) do
    Phoenix.PubSub.broadcast(Trivoltex.PubSub, @devices_topic, {:device_updated, device})
    {:ok, device}
  end

  defp broadcast_device_change(other), do: other

  defp validate_no_parent_cycle(changeset) do
    device_id = Ecto.Changeset.get_field(changeset, :id)
    parent_id = Ecto.Changeset.get_change(changeset, :parent_device_id)

    if is_binary(device_id) and is_binary(parent_id) and changeset.valid? do
      devices =
        Repo.all(from d in Device, select: %{id: d.id, parent_device_id: d.parent_device_id})

      excluded = descendant_ids(devices, device_id)

      if MapSet.member?(excluded, parent_id) do
        Ecto.Changeset.add_error(
          changeset,
          :parent_device_id,
          "cannot create a circular submeter hierarchy"
        )
      else
        changeset
      end
    else
      changeset
    end
  end

  defp descendant_ids(devices, root_id) do
    children_by_parent = Enum.group_by(devices, & &1.parent_device_id, & &1.id)
    collect_descendants([root_id], children_by_parent, MapSet.new([root_id]))
  end

  defp collect_descendants([], _children_by_parent, visited), do: visited

  defp collect_descendants([current | rest], children_by_parent, visited) do
    new_children =
      children_by_parent
      |> Map.get(current, [])
      |> Enum.reject(&MapSet.member?(visited, &1))

    visited = Enum.reduce(new_children, visited, &MapSet.put(&2, &1))
    collect_descendants(rest ++ new_children, children_by_parent, visited)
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
  Returns true if `device_id` has at least one persisted reading in the database.
  """
  def device_has_readings?(device_id) when is_binary(device_id) do
    from(r in Reading, where: r.device_id == ^device_id)
    |> Repo.exists?()
  end

  @doc """
  Returns the most recent reading for `device_id`, optionally bounded to a
  `[from, to]` UTC window, or `nil` if none exist.
  """
  def latest_reading_for_device(device_id, opts \\ []) when is_binary(device_id) do
    from_utc = Keyword.get(opts, :from)
    to_utc = Keyword.get(opts, :to)
    end_exclusive? = Keyword.get(opts, :end_exclusive?, false)

    query =
      from(r in Reading,
        where: r.device_id == ^device_id,
        order_by: [desc: r.inserted_at, desc: r.id],
        limit: 1
      )

    query =
      case from_utc do
        %DateTime{} = dt -> from(r in query, where: r.inserted_at >= ^dt)
        _ -> query
      end

    query =
      case {to_utc, end_exclusive?} do
        {%DateTime{} = dt, true} -> from(r in query, where: r.inserted_at < ^dt)
        {%DateTime{} = dt, false} -> from(r in query, where: r.inserted_at <= ^dt)
        _ -> query
      end

    Repo.one(query)
  end

  @doc """
  Returns adaptive time-series chart points for `device_id` across `[from_utc, to_utc]`.

  Automatically chooses SQL aggregation granularity via `TimeRange.bucket_spec/2`:
  - `<= 2h`: raw readings (no averaging)
  - `> 2h` and `<= 12h`: 1-minute AVG buckets
  - `> 12h` and `<= 48h`: 5-minute AVG buckets
  - `> 48h` and `<= 14d`: 30-minute AVG buckets
  - `> 14d`: 2-hour AVG buckets
  """
  def list_telemetry_series(
        device_id,
        %DateTime{} = from_utc,
        %DateTime{} = to_utc,
        opts \\ []
      )
      when is_binary(device_id) do
    spec = TimeRange.bucket_spec(from_utc, to_utc)
    end_exclusive? = Keyword.get(opts, :end_exclusive?, false)
    raw_device_id = Ecto.UUID.dump!(device_id)
    upper_op = if end_exclusive?, do: "<", else: "<="

    {rows, mode} =
      case spec.mode do
        :raw ->
          raw_limit = Keyword.get(opts, :raw_limit, 3_600)

          {:ok, %{rows: raw_rows}} =
            Repo.query(
              """
              SELECT
                ((EXTRACT(EPOCH FROM (r.inserted_at AT TIME ZONE 'UTC'))::bigint) * 1000)::bigint AS t_ms,
                r.pt::double precision,
                r.pa::double precision,
                r.pb::double precision,
                r.pc::double precision,
                r.qt::double precision,
                r.uarms::double precision,
                r.ubrms::double precision,
                r.ucrms::double precision,
                r.iarms::double precision,
                r.ibrms::double precision,
                r.icrms::double precision,
                r.itrms::double precision,
                r.pfa::double precision,
                r.pfb::double precision,
                r.pfc::double precision,
                r.pft::double precision,
                (r.ept_g IS NOT NULL) AS has_ept_g,
                (r.ept_c IS NOT NULL) AS has_ept_c,
                (r.ept IS NOT NULL) AS has_ept,
                (r.epa_g IS NOT NULL OR r.epb_g IS NOT NULL OR r.epc_g IS NOT NULL) AS has_phase_gen,
                (r.epa_c IS NOT NULL OR r.epb_c IS NOT NULL OR r.epc_c IS NOT NULL OR r.epa IS NOT NULL OR r.epb IS NOT NULL OR r.epc IS NOT NULL) AS has_phase_con
              FROM (
                SELECT
                  id, inserted_at, pt, pa, pb, pc, qt,
                  uarms, ubrms, ucrms,
                  iarms, ibrms, icrms, itrms,
                  pfa, pfb, pfc, pft,
                  ept_g, ept_c, ept,
                  epa_g, epb_g, epc_g,
                  epa_c, epb_c, epc_c,
                  epa, epb, epc
                FROM readings
                WHERE device_id = $1::uuid
                  AND inserted_at >= $2
                  AND inserted_at #{upper_op} $3
                ORDER BY inserted_at DESC, id DESC
                LIMIT $4
              ) r
              ORDER BY r.inserted_at ASC, r.id ASC
              """,
              [raw_device_id, from_utc, to_utc, raw_limit]
            )

          {raw_rows, :raw}

        :avg ->
          {:ok, %{rows: bucket_rows}} =
            Repo.query(
              """
              SELECT
                (((FLOOR(EXTRACT(EPOCH FROM (r.inserted_at AT TIME ZONE 'UTC')) / $4::double precision)::bigint) * $4::bigint) * 1000)::bigint AS bucket_t_ms,
                AVG(r.pt)::double precision AS pt,
                AVG(r.pa)::double precision AS pa,
                AVG(r.pb)::double precision AS pb,
                AVG(r.pc)::double precision AS pc,
                AVG(r.qt)::double precision AS qt,
                AVG(r.uarms)::double precision AS uarms,
                AVG(r.ubrms)::double precision AS ubrms,
                AVG(r.ucrms)::double precision AS ucrms,
                AVG(r.iarms)::double precision AS iarms,
                AVG(r.ibrms)::double precision AS ibrms,
                AVG(r.icrms)::double precision AS icrms,
                AVG(r.itrms)::double precision AS itrms,
                AVG(r.pfa)::double precision AS pfa,
                AVG(r.pfb)::double precision AS pfb,
                AVG(r.pfc)::double precision AS pfc,
                AVG(r.pft)::double precision AS pft,
                AVG(GREATEST(-r.pt, 0.0)) FILTER (WHERE r.pt IS NOT NULL)::double precision AS pt_gen,
                AVG(ABS(r.pt)) FILTER (WHERE r.pt IS NOT NULL)::double precision AS pt_abs,
                AVG(r.qt) FILTER (WHERE r.pt < 0 AND r.qt IS NOT NULL)::double precision AS qt_gen,
                BOOL_OR(r.ept_g IS NOT NULL) AS has_ept_g,
                BOOL_OR(r.ept_c IS NOT NULL) AS has_ept_c,
                BOOL_OR(r.ept IS NOT NULL) AS has_ept,
                BOOL_OR(r.epa_g IS NOT NULL OR r.epb_g IS NOT NULL OR r.epc_g IS NOT NULL) AS has_phase_gen,
                BOOL_OR(r.epa_c IS NOT NULL OR r.epb_c IS NOT NULL OR r.epc_c IS NOT NULL OR r.epa IS NOT NULL OR r.epb IS NOT NULL OR r.epc IS NOT NULL) AS has_phase_con
              FROM readings r
              WHERE r.device_id = $1::uuid
                AND r.inserted_at >= $2
                AND r.inserted_at #{upper_op} $3
              GROUP BY bucket_t_ms
              ORDER BY bucket_t_ms ASC
              """,
              [raw_device_id, from_utc, to_utc, spec.bucket_seconds]
            )

          {bucket_rows, :avg}
      end

    init_caps = %{
      has_ept_g?: false,
      has_ept_c?: false,
      has_ept?: false,
      has_phase_gen?: false,
      has_phase_con?: false
    }

    {points_rev, gen_points_rev, caps} =
      Enum.reduce(rows, {[], [], init_caps}, fn row, {pts_acc, gen_acc, caps_acc} ->
        {t_ms, pt, pa, pb, pc, qt, uarms, ubrms, ucrms, iarms, ibrms, icrms, itrms, pfa, pfb, pfc,
         pft, pt_gen, pt_abs, qt_gen, has_g, has_c, has_ept, has_pg, has_pc} =
          case mode do
            :raw ->
              [
                t_ms,
                pt,
                pa,
                pb,
                pc,
                qt,
                uarms,
                ubrms,
                ucrms,
                iarms,
                ibrms,
                icrms,
                itrms,
                pfa,
                pfb,
                pfc,
                pft,
                has_g,
                has_c,
                has_ept,
                has_pg,
                has_pc
              ] = row

              pt_gen = if is_number(pt), do: max(-pt * 1.0, 0.0), else: nil
              pt_abs = if is_number(pt), do: abs(pt * 1.0), else: nil
              qt_gen = if is_number(pt) and pt < 0 and is_number(qt), do: qt * 1.0, else: nil

              {t_ms, pt, pa, pb, pc, qt, uarms, ubrms, ucrms, iarms, ibrms, icrms, itrms, pfa,
               pfb, pfc, pft, pt_gen, pt_abs, qt_gen, has_g, has_c, has_ept, has_pg, has_pc}

            :avg ->
              [
                t_ms,
                pt,
                pa,
                pb,
                pc,
                qt,
                uarms,
                ubrms,
                ucrms,
                iarms,
                ibrms,
                icrms,
                itrms,
                pfa,
                pfb,
                pfc,
                pft,
                pt_gen,
                pt_abs,
                qt_gen,
                has_g,
                has_c,
                has_ept,
                has_pg,
                has_pc
              ] = row

              {t_ms, pt, pa, pb, pc, qt, uarms, ubrms, ucrms, iarms, ibrms, icrms, itrms, pfa,
               pfb, pfc, pft, pt_gen, pt_abs, qt_gen, has_g, has_c, has_ept, has_pg, has_pc}
          end

        t = to_int!(t_ms)

        point = %{
          t: t,
          pt: round_nullable_float(pt),
          pa: round_nullable_float(pa),
          pb: round_nullable_float(pb),
          pc: round_nullable_float(pc),
          qt: round_nullable_float(qt),
          uarms: round_nullable_float(uarms),
          ubrms: round_nullable_float(ubrms),
          ucrms: round_nullable_float(ucrms),
          iarms: round_nullable_float(iarms),
          ibrms: round_nullable_float(ibrms),
          icrms: round_nullable_float(icrms),
          itrms: round_nullable_float(itrms),
          pfa: round_nullable_pf(pfa),
          pfb: round_nullable_pf(pfb),
          pfc: round_nullable_pf(pfc),
          pft: round_nullable_pf(pft)
        }

        gen_point = [
          t,
          round_nullable_float(pt_gen),
          round_nullable_float(pt_abs),
          round_nullable_float(qt_gen),
          round_nullable_float(qt)
        ]

        next_caps = %{
          has_ept_g?: caps_acc.has_ept_g? or has_g == true,
          has_ept_c?: caps_acc.has_ept_c? or has_c == true,
          has_ept?: caps_acc.has_ept? or has_ept == true,
          has_phase_gen?: caps_acc.has_phase_gen? or has_pg == true,
          has_phase_con?: caps_acc.has_phase_con? or has_pc == true
        }

        {[point | pts_acc], [gen_point | gen_acc], next_caps}
      end)

    %{
      bucket_spec: spec,
      points: Enum.reverse(points_rev),
      generation_points: Enum.reverse(gen_points_rev),
      capabilities: caps
    }
  end

  defp to_int!(val) when is_integer(val), do: val
  defp to_int!(%Decimal{} = d), do: Decimal.to_integer(d)
  defp to_int!(val) when is_float(val), do: round(val)

  defp round_nullable_float(nil), do: nil
  defp round_nullable_float(val) when is_number(val), do: Float.round(val * 1.0, 2)

  defp round_nullable_pf(nil), do: nil
  defp round_nullable_pf(val) when is_number(val), do: Float.round(val * 1.0, 3)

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
