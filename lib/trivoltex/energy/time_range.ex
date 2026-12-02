defmodule Trivoltex.Energy.TimeRange do
  @moduledoc """
  Shared Datadog-style time range state, URL parsing/serialization,
  local timezone datetime conversion (via PostgreSQL IANA tzdb),
  and adaptive SQL bucketing rules for `DashboardLive` and `OverviewLive`.
  """

  alias Trivoltex.Repo

  @default_timezone "America/Sao_Paulo"
  @max_timezone_length 64

  @presets [
    %{key: "15m", label: "15m", seconds: 900},
    %{key: "1h", label: "1h", seconds: 3_600},
    %{key: "6h", label: "6h", seconds: 21_600},
    %{key: "24h", label: "24h", seconds: 86_400},
    %{key: "today", label: "Today", seconds: nil},
    %{key: "7d", label: "7d", seconds: 7 * 86_400}
  ]

  @preset_keys Enum.map(@presets, & &1.key)
  @preset_map Map.new(@presets, &{&1.key, &1})

  @enforce_keys [:mode, :from_utc, :to_utc, :timezone, :pinned?]
  defstruct [
    :mode,
    :preset,
    :date,
    :from_utc,
    :to_utc,
    :timezone,
    :pinned?,
    :end_exclusive?,
    :local_from_str,
    :local_to_str,
    :range_label
  ]

  @type mode :: :preset | :date | :custom
  @type t :: %__MODULE__{
          mode: mode(),
          preset: String.t() | nil,
          date: Date.t() | nil,
          from_utc: DateTime.t(),
          to_utc: DateTime.t(),
          timezone: String.t(),
          pinned?: boolean(),
          end_exclusive?: boolean(),
          local_from_str: String.t(),
          local_to_str: String.t(),
          range_label: String.t()
        }

  def default_timezone, do: @default_timezone
  def presets, do: @presets
  def preset_keys, do: @preset_keys

  def valid_preset?(key) when is_binary(key), do: Map.has_key?(@preset_map, key)
  def valid_preset?(_), do: false

  def preset_seconds(key) when is_binary(key) do
    case Map.get(@preset_map, key) do
      %{seconds: seconds} -> seconds
      _ -> nil
    end
  end

  def preset_seconds(_), do: nil

  @doc """
  Validates an IANA timezone string against PostgreSQL's `pg_timezone_names`.
  Returns `@default_timezone` when missing or invalid.
  """
  def normalize_timezone(tz) when is_binary(tz) do
    trimmed = String.trim(tz)

    if trimmed != "" and byte_size(trimmed) <= @max_timezone_length and
         Regex.match?(~r/^[A-Za-z0-9_+\-\/]+$/, trimmed) do
      case Repo.query("SELECT name FROM pg_timezone_names WHERE name = $1 LIMIT 1", [trimmed]) do
        {:ok, %{rows: [[valid_name]]}} -> valid_name
        _ -> @default_timezone
      end
    else
      @default_timezone
    end
  end

  def normalize_timezone(_), do: @default_timezone

  @doc """
  Returns the current local calendar date for `timezone`.
  """
  def local_today(timezone \\ @default_timezone) do
    tz = normalize_timezone(timezone)

    case Repo.query("SELECT (now() AT TIME ZONE $1)::date", [tz]) do
      {:ok, %{rows: [[%Date{} = today]]}} -> today
      _ -> Date.utc_today()
    end
  end

  @doc """
  Computes adaptive time-series aggregation granularity based on `to_utc - from_utc`:

    * `<= 2 hours` -> `:raw` (no averaging)
    * `> 2 hours` and `<= 12 hours` -> `60s` (`1m avg`)
    * `> 12 hours` and `<= 48 hours` -> `300s` (`5m avg`)
    * `> 48 hours` and `<= 14 days` -> `1800s` (`30m avg`)
    * `> 14 days` -> `7200s` (`2h avg`)
  """
  def bucket_spec(%DateTime{} = from_utc, %DateTime{} = to_utc) do
    span_seconds = max(0, DateTime.diff(to_utc, from_utc, :second))

    cond do
      span_seconds <= 2 * 3_600 ->
        %{mode: :raw, bucket_seconds: 0, label: "Raw"}

      span_seconds <= 12 * 3_600 ->
        %{mode: :avg, bucket_seconds: 60, label: "1m avg"}

      span_seconds <= 48 * 3_600 ->
        %{mode: :avg, bucket_seconds: 300, label: "5m avg"}

      span_seconds <= 14 * 86_400 ->
        %{mode: :avg, bucket_seconds: 1_800, label: "30m avg"}

      true ->
        %{mode: :avg, bucket_seconds: 7_200, label: "2h avg"}
    end
  end

  def bucket_spec(%__MODULE__{from_utc: from_utc, to_utc: to_utc}) do
    bucket_spec(from_utc, to_utc)
  end

  @doc """
  Computes the bar grouping granularity for OverviewLive's energy delta chart:
    * `<= 48 hours` -> `:hourly`
    * `> 48 hours` -> `:daily`
  """
  def energy_granularity(%DateTime{} = from_utc, %DateTime{} = to_utc) do
    span_seconds = max(0, DateTime.diff(to_utc, from_utc, :second))
    if span_seconds <= 48 * 3_600, do: :hourly, else: :daily
  end

  def energy_granularity(%__MODULE__{from_utc: from_utc, to_utc: to_utc}) do
    energy_granularity(from_utc, to_utc)
  end

  @doc """
  Returns exact duration in seconds (`to_utc - from_utc`).
  """
  def span_seconds(%__MODULE__{from_utc: from_utc, to_utc: to_utc}) do
    max(1, DateTime.diff(to_utc, from_utc, :second))
  end

  @doc """
  Parses URL query parameters into a `%TimeRange{}`.

  Precedence:
  1. Valid `from` + `to` UTC ISO-8601 timestamps where `from < to` -> `:custom` (pinned)
  2. Valid `date` (`YYYY-MM-DD`) -> `:date` (live if local today, pinned otherwise)
  3. Valid `range` (or legacy `window`) preset (`15m`, `1h`, `6h`, `24h`, `today`, `7d`) -> `:preset` (live)
  4. Fallback to `default_preset` (`"1h"` or `"today"`).

  Options:
  - `:default_preset` - `"1h"` (default) or `"today"`
  - `:timezone` - IANA timezone string (default `"America/Sao_Paulo"`)
  - `:today_full_day?` - when `true` (e.g. OverviewLive), `"today"` spans `00:00` to next `00:00`;
    when `false` (e.g. DashboardLive), `"today"` spans `00:00` to `now`.
  - `:now` - UTC `DateTime` override for deterministic testing.
  """
  def from_params(params, opts \\ []) when is_map(params) do
    default_preset = Keyword.get(opts, :default_preset, "1h")
    tz = normalize_timezone(Keyword.get(opts, :timezone, @default_timezone))
    today_full_day? = Keyword.get(opts, :today_full_day?, false)
    now = Keyword.get(opts, :now, DateTime.utc_now()) |> DateTime.truncate(:second)

    cond do
      match?({:ok, _, _}, parse_iso_pair(params["from"], params["to"])) ->
        {:ok, from_utc, to_utc} = parse_iso_pair(params["from"], params["to"])
        {build_custom(from_utc, to_utc, tz), true}

      match?({:ok, _}, parse_iso_date(params["date"])) ->
        {:ok, date} = parse_iso_date(params["date"])
        {build_date(date, tz, now, today_full_day?), true}

      valid_preset?(params["range"]) ->
        {build_preset(params["range"], tz, now, today_full_day?), true}

      valid_preset?(params["window"]) ->
        {build_preset(params["window"], tz, now, today_full_day?), false}

      true ->
        {build_preset(default_preset, tz, now, today_full_day?), false}
    end
  end

  @doc """
  Builds a live preset range (`15m`, `1h`, `6h`, `24h`, `today`, `7d`).
  """
  def build_preset(preset, timezone, now \\ DateTime.utc_now(), today_full_day? \\ false) do
    tz = normalize_timezone(timezone)
    now = DateTime.truncate(now, :second)
    key = if valid_preset?(preset), do: preset, else: "1h"

    case key do
      "today" ->
        %{day_start_utc: start_utc, day_end_utc: end_utc, local_today: local_today} =
          day_bounds_for_now(tz, now)

        {to_utc, end_exclusive?} =
          if today_full_day? do
            {end_utc, true}
          else
            # Guard against clock skew just after midnight
            effective_to =
              if DateTime.compare(now, start_utc) == :gt,
                do: now,
                else: DateTime.add(start_utc, 60, :second)

            {effective_to, false}
          end

        finalize(%__MODULE__{
          mode: :preset,
          preset: "today",
          date: local_today,
          from_utc: start_utc,
          to_utc: to_utc,
          timezone: tz,
          pinned?: false,
          end_exclusive?: end_exclusive?
        })

      rolling_key ->
        seconds = Map.fetch!(@preset_map, rolling_key).seconds
        from_utc = DateTime.add(now, -seconds, :second)

        finalize(%__MODULE__{
          mode: :preset,
          preset: rolling_key,
          date: nil,
          from_utc: from_utc,
          to_utc: now,
          timezone: tz,
          pinned?: false,
          end_exclusive?: false
        })
    end
  end

  @doc """
  Builds a single local calendar day range (`?date=YYYY-MM-DD`).
  """
  def build_date(%Date{} = date, timezone, now \\ DateTime.utc_now(), today_full_day? \\ true) do
    tz = normalize_timezone(timezone)
    now = DateTime.truncate(now, :second)

    %{day_start_utc: start_utc, day_end_utc: end_utc, local_today: local_today} =
      day_bounds(date, tz, now)

    is_today? = Date.compare(date, local_today) == :eq

    {to_utc, end_exclusive?} =
      if is_today? and not today_full_day? do
        effective_to =
          if DateTime.compare(now, start_utc) == :gt,
            do: now,
            else: DateTime.add(start_utc, 60, :second)

        {effective_to, false}
      else
        {end_utc, true}
      end

    finalize(%__MODULE__{
      mode: :date,
      preset: if(is_today?, do: "today", else: nil),
      date: date,
      from_utc: start_utc,
      to_utc: to_utc,
      timezone: tz,
      pinned?: not is_today?,
      end_exclusive?: end_exclusive?
    })
  end

  @doc """
  Builds a pinned custom/brushed range `[from_utc, to_utc]`.
  """
  def build_custom(%DateTime{} = from_utc, %DateTime{} = to_utc, timezone) do
    tz = normalize_timezone(timezone)

    finalize(%__MODULE__{
      mode: :custom,
      preset: nil,
      date: nil,
      from_utc: DateTime.truncate(from_utc, :second),
      to_utc: DateTime.truncate(to_utc, :second),
      timezone: tz,
      pinned?: true,
      end_exclusive?: false
    })
  end

  @doc """
  Shifts a `%TimeRange{}` backward (`:prev`) or forward (`:next`) by one window span.
  - Calendar day ranges (`:date` or `"today"` preset) step by whole local calendar days,
    clamped at `local_today`.
  - Rolling preset and custom ranges step by their exact `span_seconds`, clamping `:next`
    to `now` when reaching the present.
  """
  def shift(%__MODULE__{} = range, direction, opts \\ [])
      when direction in [:prev, :next] do
    now = Keyword.get(opts, :now, DateTime.utc_now()) |> DateTime.truncate(:second)
    today_full_day? = Keyword.get(opts, :today_full_day?, false)

    case {range.mode, range.preset, range.date, direction} do
      {:date, _, %Date{} = date, :prev} ->
        build_date(Date.add(date, -1), range.timezone, now, today_full_day?)

      {:date, _, %Date{} = date, :next} ->
        today = local_today(range.timezone)
        target = Date.add(date, 1)
        clamped = if Date.compare(target, today) == :gt, do: today, else: target
        build_date(clamped, range.timezone, now, today_full_day?)

      {:preset, "today", %Date{} = date, :prev} ->
        build_date(Date.add(date, -1), range.timezone, now, today_full_day?)

      {:preset, "today", _, :next} ->
        build_preset("today", range.timezone, now, today_full_day?)

      {_, _, _, :prev} ->
        span = span_seconds(range)
        new_to = range.from_utc
        new_from = DateTime.add(new_to, -span, :second)
        build_custom(new_from, new_to, range.timezone)

      {_, _, _, :next} ->
        span = span_seconds(range)
        new_from = range.to_utc
        new_to = DateTime.add(new_from, span, :second)

        if DateTime.compare(new_to, now) in [:gt, :eq] do
          build_custom(DateTime.add(now, -span, :second), now, range.timezone)
        else
          build_custom(new_from, new_to, range.timezone)
        end
    end
  end

  @doc """
  Parses and validates a manual local-timezone datetime form submission
  (`YYYY-MM-DD HH:mm` or `YYYY-MM-DDTHH:mm`, optional `:ss`).

  Returns `{:ok, from_utc, to_utc}` or `{:error, reason}` where `reason` is one of:
  - `:empty`
  - `:invalid_from`
  - `:invalid_to`
  - `:invalid_order` (`from >= to`)
  """
  def parse_local_range(from_str, to_str, timezone) do
    tz = normalize_timezone(timezone)
    from_trimmed = String.trim(to_string(from_str || ""))
    to_trimmed = String.trim(to_string(to_str || ""))

    cond do
      from_trimmed == "" or to_trimmed == "" ->
        {:error, :empty}

      true ->
        with {:ok, from_ndt} <- parse_local_naive(from_trimmed, :invalid_from),
             {:ok, to_ndt} <- parse_local_naive(to_trimmed, :invalid_to),
             {:ok, from_utc, to_utc} <- local_pair_to_utc(from_ndt, to_ndt, tz) do
          if DateTime.compare(from_utc, to_utc) == :lt do
            {:ok, from_utc, to_utc}
          else
            {:error, :invalid_order}
          end
        end
    end
  end

  @doc """
  Parses and validates a pair of UTC ISO-8601 strings (e.g. from chart brush or URL).
  Returns `{:ok, from_utc, to_utc}` when both parse and `from_utc < to_utc`.
  """
  def parse_iso_pair(from_str, to_str) when is_binary(from_str) and is_binary(to_str) do
    with {:ok, from_dt, _} <- DateTime.from_iso8601(String.trim(from_str)),
         {:ok, to_dt, _} <- DateTime.from_iso8601(String.trim(to_str)),
         :lt <- DateTime.compare(from_dt, to_dt) do
      {:ok, DateTime.truncate(from_dt, :second), DateTime.truncate(to_dt, :second)}
    else
      _ -> :error
    end
  end

  def parse_iso_pair(_, _), do: :error

  @doc """
  Serializes a `%TimeRange{}` to URL query params keyword list.
  """
  def to_query_params(%__MODULE__{mode: :custom, from_utc: from_utc, to_utc: to_utc}) do
    [
      from: DateTime.to_iso8601(DateTime.truncate(from_utc, :second)),
      to: DateTime.to_iso8601(DateTime.truncate(to_utc, :second))
    ]
  end

  def to_query_params(%__MODULE__{mode: :date, date: %Date{} = date}) do
    [date: Date.to_iso8601(date)]
  end

  def to_query_params(%__MODULE__{mode: :preset, preset: preset}) do
    [range: preset]
  end

  @doc """
  Computes exact UTC bounds `[day_start_utc, day_end_utc)` for `date` in `timezone`.
  """
  def day_bounds(%Date{} = date, timezone \\ @default_timezone, now \\ DateTime.utc_now()) do
    tz = normalize_timezone(timezone)

    {:ok, %{rows: [[day_start_utc, day_end_utc, local_today]]}} =
      Repo.query(
        """
        SELECT
          (($1::date::timestamp AT TIME ZONE $2) AT TIME ZONE 'UTC') AS day_start_utc,
          ((($1::date + interval '1 day')::timestamp AT TIME ZONE $2) AT TIME ZONE 'UTC') AS day_end_utc,
          ($3::timestamptz AT TIME ZONE $2)::date AS local_today
        """,
        [date, tz, now]
      )

    %{
      timezone: tz,
      date: date,
      day_start_utc: to_utc_datetime!(day_start_utc),
      day_end_utc: to_utc_datetime!(day_end_utc),
      local_today: local_today
    }
  end

  defp day_bounds_for_now(tz, now) do
    {:ok, %{rows: [[local_today]]}} =
      Repo.query("SELECT ($1::timestamptz AT TIME ZONE $2)::date", [now, tz])

    day_bounds(local_today, tz, now)
  end

  defp finalize(%__MODULE__{} = tr) do
    display_to_utc =
      if tr.end_exclusive? do
        DateTime.add(tr.to_utc, -60, :second)
      else
        tr.to_utc
      end

    {local_from, local_to} = utc_pair_to_local(tr.from_utc, display_to_utc, tr.timezone)
    local_from_str = format_local_input(local_from)
    local_to_str = format_local_input(local_to)
    range_label = format_compact_range(local_from, local_to)

    %{
      tr
      | local_from_str: local_from_str,
        local_to_str: local_to_str,
        range_label: range_label
    }
  end

  defp utc_pair_to_local(%DateTime{} = from_utc, %DateTime{} = to_utc, tz) do
    {:ok, %{rows: [[local_from, local_to]]}} =
      Repo.query(
        """
        SELECT
          ($1::timestamptz AT TIME ZONE $3) AS local_from,
          ($2::timestamptz AT TIME ZONE $3) AS local_to
        """,
        [from_utc, to_utc, tz]
      )

    {to_naive!(local_from), to_naive!(local_to)}
  end

  defp local_pair_to_utc(%NaiveDateTime{} = from_ndt, %NaiveDateTime{} = to_ndt, tz) do
    {:ok, %{rows: [[from_utc, to_utc]]}} =
      Repo.query(
        """
        SELECT
          (($1::timestamp AT TIME ZONE $3) AT TIME ZONE 'UTC') AS from_utc,
          (($2::timestamp AT TIME ZONE $3) AT TIME ZONE 'UTC') AS to_utc
        """,
        [from_ndt, to_ndt, tz]
      )

    {:ok, to_utc_datetime!(from_utc), to_utc_datetime!(to_utc)}
  end

  defp parse_local_naive(str, error_tag) do
    normalized =
      str
      |> String.trim()
      |> String.replace("T", " ")

    case Regex.run(~r/^(\d{4})-(\d{2})-(\d{2})\s+(\d{2}):(\d{2})(?::(\d{2}))?$/, normalized) do
      [_, y, mo, d, h, mi | rest] ->
        sec =
          case rest do
            [s] when is_binary(s) and s != "" -> String.to_integer(s)
            _ -> 0
          end

        case NaiveDateTime.new(
               String.to_integer(y),
               String.to_integer(mo),
               String.to_integer(d),
               String.to_integer(h),
               String.to_integer(mi),
               sec
             ) do
          {:ok, ndt} -> {:ok, ndt}
          _ -> {:error, error_tag}
        end

      _ ->
        {:error, error_tag}
    end
  end

  defp parse_iso_date(str) when is_binary(str) do
    Date.from_iso8601(String.trim(str))
  end

  defp parse_iso_date(_), do: :error

  defp format_local_input(%NaiveDateTime{} = ndt) do
    Calendar.strftime(ndt, "%Y-%m-%d %H:%M")
  end

  defp format_compact_range(%NaiveDateTime{} = from_ndt, %NaiveDateTime{} = to_ndt) do
    same_day? = NaiveDateTime.to_date(from_ndt) == NaiveDateTime.to_date(to_ndt)

    if same_day? do
      "#{Calendar.strftime(from_ndt, "%Y-%m-%d %H:%M")} – #{Calendar.strftime(to_ndt, "%H:%M")}"
    else
      "#{Calendar.strftime(from_ndt, "%d/%m %H:%M")} – #{Calendar.strftime(to_ndt, "%d/%m %H:%M")}"
    end
  end

  defp to_utc_datetime!(%DateTime{} = dt), do: DateTime.truncate(dt, :second)

  defp to_utc_datetime!(%NaiveDateTime{} = ndt) do
    ndt
    |> NaiveDateTime.truncate(:second)
    |> DateTime.from_naive!("Etc/UTC")
  end

  defp to_naive!(%NaiveDateTime{} = ndt), do: NaiveDateTime.truncate(ndt, :second)

  defp to_naive!(%DateTime{} = dt),
    do: dt |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)
end
