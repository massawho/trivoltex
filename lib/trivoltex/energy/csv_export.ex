defmodule Trivoltex.Energy.CsvExport do
  @moduledoc """
  Streaming RFC 4180 CSV exporter for raw `readings` rows over a `%TimeRange{}`.

  Hardware-agnostic: inspects which of the 47 typed metric columns contain at least
  one non-nil value in the requested slice so exports omit permanently empty columns
  while preserving every recorded raw register in canonical order.
  """

  alias Trivoltex.Energy.Device
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Energy.TimeRange
  alias Trivoltex.Repo

  @metadata_headers ~w(timestamp_utc timestamp_local timezone device_name device_ref device_role)
  @batch_size 1_000

  @doc """
  Builds URL query parameters for `/exports/readings.csv` matching a `%TimeRange{}`
  and scope (`:overview` or `:device_id`).
  """
  def query_params(%TimeRange{} = time_range, opts \\ []) do
    base = TimeRange.to_query_params(time_range)

    extra =
      [{"tz", time_range.timezone}]
      |> maybe_put_param("device_id", Keyword.get(opts, :device_id))
      |> maybe_put_param("scope", normalize_scope_param(Keyword.get(opts, :scope)))

    base ++ extra
  end

  @doc """
  Builds a clean, sanitized download filename for the exported CSV.
  """
  def filename(%TimeRange{} = time_range, opts \\ []) do
    prefix =
      case {Keyword.get(opts, :device), Keyword.get(opts, :scope)} do
        {%Device{ref: ref, name: name}, _} ->
          slugify(if(is_binary(ref) and String.trim(ref) != "", do: ref, else: name))

        {_, :overview} ->
          "overview"

        _ ->
          "all-meters"
      end

    period_part =
      case time_range do
        %TimeRange{mode: :date, date: %Date{} = date} ->
          Date.to_iso8601(date)

        %TimeRange{mode: :preset, preset: preset} when is_binary(preset) ->
          stamp = Calendar.strftime(time_range.to_utc, "%Y%m%d-%H%M")
          "#{slugify(preset)}-#{stamp}"

        %TimeRange{from_utc: from_utc, to_utc: to_utc} ->
          "#{Calendar.strftime(from_utc, "%Y%m%d-%H%M")}_to_#{Calendar.strftime(to_utc, "%Y%m%d-%H%M")}"
      end

    "trivoltex-#{prefix}-#{period_part}.csv"
  end

  @doc """
  Streams the CSV header and all matching raw `readings` rows into `reducer.(iodata, acc)`.

  `reducer` must return `{:cont, next_acc}` to continue streaming or `{:halt, final_acc}`
  to stop early (e.g. when a client closes the HTTP connection). Returns the final accumulator.
  """
  def stream_readings_csv(%TimeRange{} = time_range, opts, acc, reducer)
      when is_list(opts) and is_function(reducer, 2) do
    {where_sql, base_params} = build_filter_sql(time_range, opts)
    active_fields = detect_active_metric_fields(where_sql, base_params)

    header_fields = @metadata_headers ++ Enum.map(active_fields, &Atom.to_string/1)
    header_line = encode_row(header_fields)

    case reducer.(header_line, acc) do
      {:cont, next_acc} ->
        stream_rows(where_sql, base_params, time_range.timezone, active_fields, next_acc, reducer)

      {:halt, final_acc} ->
        final_acc
    end
  end

  @doc """
  Encodes a single CSV row (RFC 4180) ending with CRLF.
  """
  def encode_row(values) when is_list(values) do
    [Enum.map_intersperse(values, ",", &encode_cell/1), "\r\n"]
  end

  defp stream_rows(where_sql, base_params, timezone, active_fields, acc, reducer) do
    tz_idx = length(base_params) + 1
    params = base_params ++ [timezone]

    metric_select =
      case active_fields do
        [] ->
          ""

        fields ->
          cols = Enum.map_join(fields, ", ", &"r.#{&1}")
          ", #{cols}"
      end

    sql = """
    SELECT
      to_char(r.inserted_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS timestamp_utc,
      to_char((r.inserted_at AT TIME ZONE 'UTC') AT TIME ZONE $#{tz_idx}, 'YYYY-MM-DD HH24:MI:SS') AS timestamp_local,
      d.name,
      d.ref,
      d.role#{metric_select}
    FROM readings r
    JOIN devices d ON d.id = r.device_id
    WHERE #{where_sql}
    ORDER BY r.inserted_at ASC, d.ref ASC, r.id ASC
    """

    {:ok, final_acc} =
      Repo.transaction(
        fn ->
          stream = Ecto.Adapters.SQL.stream(Repo, sql, params, max_rows: @batch_size)

          Enum.reduce_while(stream, acc, fn %{rows: rows}, current_acc ->
            iodata =
              Enum.map(rows, fn [ts_utc, ts_local, dev_name, dev_ref, dev_role | metric_vals] ->
                row = [
                  ts_utc,
                  ts_local,
                  timezone,
                  sanitize_text_cell(dev_name),
                  sanitize_text_cell(dev_ref),
                  dev_role || "auto"
                  | Enum.map(metric_vals, &format_metric_cell/1)
                ]

                encode_row(row)
              end)

            reducer.(iodata, current_acc)
          end)
        end,
        timeout: :infinity
      )

    final_acc
  end

  defp detect_active_metric_fields(where_sql, params) do
    fields = Reading.metric_fields()
    checks = Enum.map_join(fields, ", ", &"BOOL_OR(r.#{&1} IS NOT NULL)")

    sql = """
    SELECT #{checks}
    FROM readings r
    JOIN devices d ON d.id = r.device_id
    WHERE #{where_sql}
    """

    case Repo.query(sql, params) do
      {:ok, %{rows: [flags]}} when is_list(flags) ->
        fields
        |> Enum.zip(flags)
        |> Enum.filter(fn {_field, present?} -> present? == true end)
        |> Enum.map(fn {field, _} -> field end)

      _ ->
        []
    end
  end

  defp build_filter_sql(%TimeRange{} = range, opts) do
    upper_op = if range.end_exclusive?, do: "<", else: "<="
    base_clauses = ["r.inserted_at >= $1", "r.inserted_at #{upper_op} $2"]
    base_params = [range.from_utc, range.to_utc]

    case {Keyword.get(opts, :device_id), Keyword.get(opts, :scope)} do
      {device_id, _} when is_binary(device_id) ->
        raw_id = Ecto.UUID.dump!(device_id)
        {Enum.join(base_clauses ++ ["r.device_id = $3::uuid"], " AND "), base_params ++ [raw_id]}

      {_, :overview} ->
        {Enum.join(base_clauses ++ ["d.include_in_overview = TRUE"], " AND "), base_params}

      _ ->
        {Enum.join(base_clauses, " AND "), base_params}
    end
  end

  defp format_metric_cell(nil), do: ""
  defp format_metric_cell(%Decimal{} = val), do: Decimal.to_string(val, :normal)
  defp format_metric_cell(val) when is_integer(val), do: Integer.to_string(val)

  defp format_metric_cell(val) when is_float(val) do
    :erlang.float_to_binary(val, [:compact, decimals: 6])
  end

  defp format_metric_cell(val), do: to_string(val)

  # Defuse spreadsheet formula injection (=, +, -, @, tab, CR) on free-text metadata cells only.
  defp sanitize_text_cell(nil), do: ""

  defp sanitize_text_cell(str) when is_binary(str) do
    case str do
      <<first, _::binary>> when first in [?=, ?+, ?-, ?@, ?\t, ?\r] -> "'" <> str
      _ -> str
    end
  end

  defp sanitize_text_cell(other), do: sanitize_text_cell(to_string(other))

  defp encode_cell(nil), do: ""

  defp encode_cell(val) when is_binary(val) do
    if String.contains?(val, [",", "\"", "\n", "\r"]) do
      ["\"", String.replace(val, "\"", "\"\""), "\""]
    else
      val
    end
  end

  defp encode_cell(val), do: val |> to_string() |> encode_cell()

  defp maybe_put_param(params, _key, nil), do: params
  defp maybe_put_param(params, _key, ""), do: params
  defp maybe_put_param(params, key, val), do: params ++ [{key, val}]

  defp normalize_scope_param(:overview), do: "overview"
  defp normalize_scope_param("overview"), do: "overview"
  defp normalize_scope_param(_), do: nil

  defp slugify(nil), do: "meter"

  defp slugify(value) do
    value
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/u, "-")
    |> String.trim("-")
    |> case do
      "" -> "meter"
      slug -> String.slice(slug, 0, 48)
    end
  end
end
