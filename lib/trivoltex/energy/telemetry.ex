defmodule Trivoltex.Energy.Telemetry do
  @moduledoc """
  Pure, hardware-agnostic telemetry projections derived solely from the
  non-nil typed columns of a `Trivoltex.Energy.Reading`.
  """

  alias Trivoltex.Energy.Reading

  @inactive_voltage_threshold 5.0
  @low_power_factor_threshold 0.92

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

  @windows [
    %{key: "15m", label: "15m", seconds: 900},
    %{key: "1h", label: "1h", seconds: 3_600},
    %{key: "6h", label: "6h", seconds: 21_600},
    %{key: "24h", label: "24h", seconds: 86_400}
  ]

  @window_map Map.new(@windows, &{&1.key, &1})

  def inactive_voltage_threshold, do: @inactive_voltage_threshold
  def low_power_factor_threshold, do: @low_power_factor_threshold
  def total_metric_count, do: length(@metric_fields)
  def windows, do: @windows

  def normalize_window(window) when is_binary(window) do
    if Map.has_key?(@window_map, window), do: window, else: "1h"
  end

  def normalize_window(_), do: "1h"

  def window_since(window, now \\ DateTime.utc_now()) do
    %{seconds: seconds} = Map.fetch!(@window_map, normalize_window(window))
    DateTime.add(now, -seconds, :second)
  end

  def window_seconds(window) do
    %{seconds: seconds} = Map.fetch!(@window_map, normalize_window(window))
    seconds
  end

  @doc """
  Counts how many of the 41 typed electrical metric columns are non-nil.
  """
  def reported_register_count(nil), do: 0

  def reported_register_count(%Reading{} = reading) do
    Enum.count(@metric_fields, &(not is_nil(Map.get(reading, &1))))
  end

  @doc """
  Classifies net active power (`pt`) direction strictly from its sign:
  `>= 0` is `:importing`, `< 0` is `:exporting`, `nil` is `:unavailable`.
  """
  def power_direction(nil), do: :unavailable
  def power_direction(%Reading{pt: nil}), do: :unavailable
  def power_direction(%Reading{pt: pt}) when is_number(pt) and pt >= 0, do: :importing
  def power_direction(%Reading{pt: pt}) when is_number(pt) and pt < 0, do: :exporting

  @doc """
  Returns true when a power factor value is present and its magnitude is strictly
  below `threshold` (default `0.92`). Negative values during solar export are
  evaluated by magnitude (`abs(pf) < threshold`).
  """
  def low_power_factor?(pf, threshold \\ @low_power_factor_threshold)

  def low_power_factor?(pf, threshold) when is_number(pf) and is_number(threshold),
    do: abs(pf) < threshold

  def low_power_factor?(_, _), do: false

  @doc """
  Returns true when a power factor value is negative (solar export quadrant).
  """
  def exporting_power_factor?(pf) when is_number(pf), do: pf < 0
  def exporting_power_factor?(_), do: false

  @doc """
  Resolves energy totals strictly by field presence:
  uses bidirectional `ept_c` / `ept_g` when either is non-nil, falling back to `ept`.
  """
  def energy_summary(nil), do: %{mode: :unavailable}

  def energy_summary(%Reading{ept_g: ept_g, ept_c: ept_c, ept: ept}) do
    cond do
      not is_nil(ept_g) or not is_nil(ept_c) ->
        {net_direction, net_magnitude, net_basis} =
          cond do
            not (is_number(ept_c) and is_number(ept_g)) ->
              {:unavailable, nil, nil}

            ept_g > ept_c ->
              {:export, ept_g - ept_c, "Gen − Con"}

            ept_c > ept_g ->
              {:import, ept_c - ept_g, "Con − Gen"}

            true ->
              {:balanced, 0.0, "Gen = Con"}
          end

        %{
          mode: :bidirectional,
          consumed: ept_c,
          generated: ept_g,
          net_direction: net_direction,
          net_magnitude: net_magnitude,
          net_basis: net_basis
        }

      not is_nil(ept) ->
        %{
          mode: :total,
          total: ept
        }

      true ->
        %{mode: :unavailable}
    end
  end

  @doc """
  Builds the per-phase balance breakdown for phases A, B, and C, separating
  active phases (`u*rms >= inactive_voltage_v`) from inactive phases (`u*rms` is
  nil or `< inactive_voltage_v`).
  """
  def phase_matrix(reading, opts \\ [])

  def phase_matrix(nil, _opts) do
    %{
      phases: [],
      active_phases: [],
      inactive_phases: [],
      has_apparent_power?: false,
      has_reactive_power?: false,
      has_power_factor?: false
    }
  end

  def phase_matrix(%Reading{} = reading, opts) do
    pf_threshold = Keyword.get(opts, :pf_threshold, @low_power_factor_threshold)
    inactive_voltage_v = Keyword.get(opts, :inactive_voltage_v, @inactive_voltage_threshold)

    raw_phases = [
      build_phase(
        :a,
        "Phase A",
        "L1",
        reading.uarms,
        reading.iarms,
        reading.pa,
        reading.qa,
        reading.sa,
        reading.pfa,
        pf_threshold,
        inactive_voltage_v
      ),
      build_phase(
        :b,
        "Phase B",
        "L2",
        reading.ubrms,
        reading.ibrms,
        reading.pb,
        reading.qb,
        reading.sb,
        reading.pfb,
        pf_threshold,
        inactive_voltage_v
      ),
      build_phase(
        :c,
        "Phase C",
        "L3",
        reading.ucrms,
        reading.icrms,
        reading.pc,
        reading.qc,
        reading.sc,
        reading.pfc,
        pf_threshold,
        inactive_voltage_v
      )
    ]

    total_active_magnitude =
      raw_phases
      |> Enum.filter(& &1.active?)
      |> Enum.reduce(0.0, fn phase, acc ->
        if is_number(phase.active_power), do: acc + abs(phase.active_power), else: acc
      end)

    phases =
      Enum.map(raw_phases, fn phase ->
        share_pct =
          if phase.active? and is_number(phase.active_power) and total_active_magnitude > 0 do
            abs(phase.active_power) / total_active_magnitude * 100.0
          else
            nil
          end

        Map.put(phase, :load_share_pct, share_pct)
      end)

    {active_phases, inactive_phases} = Enum.split_with(phases, & &1.active?)

    %{
      phases: phases,
      active_phases: active_phases,
      inactive_phases: inactive_phases,
      has_apparent_power?: Enum.any?(active_phases, &(not is_nil(&1.apparent_power))),
      has_reactive_power?: Enum.any?(active_phases, &(not is_nil(&1.reactive_power))),
      has_power_factor?: Enum.any?(active_phases, &(not is_nil(&1.power_factor)))
    }
  end

  defp build_phase(key, label, short, voltage, current, p, q, s, pf, pf_threshold, inactive_v) do
    active? = is_number(voltage) and voltage >= inactive_v

    inactive_reason =
      cond do
        active? -> nil
        is_nil(voltage) -> :no_signal
        true -> :below_threshold
      end

    %{
      key: key,
      label: label,
      short: short,
      active?: active?,
      inactive_reason: inactive_reason,
      voltage: voltage,
      current: current,
      active_power: p,
      reactive_power: q,
      apparent_power: s,
      power_factor: pf,
      low_pf?: low_power_factor?(pf, pf_threshold),
      exporting_pf?: exporting_power_factor?(pf)
    }
  end

  @doc """
  Returns populated secondary diagnostic register groups.
  Any group whose registers are all `nil` is omitted automatically.
  """
  def secondary_groups(nil), do: []

  def secondary_groups(%Reading{} = reading) do
    [
      %{
        id: "phase-angles",
        title: "Phase Angles",
        description: "Voltage-to-current displacement per phase",
        registers: [
          register("pga", "Phase A Angle", reading.pga, "°", 1),
          register("pgb", "Phase B Angle", reading.pgb, "°", 1),
          register("pgc", "Phase C Angle", reading.pgc, "°", 1)
        ]
      },
      %{
        id: "line-angles",
        title: "Line-to-Line Angles",
        description: "Inter-phase voltage vector separation",
        registers: [
          register("yuaub", "Ua–Ub Angle", reading.yuaub, "°", 1),
          register("yuauc", "Ua–Uc Angle", reading.yuauc, "°", 1),
          register("yubuc", "Ub–Uc Angle", reading.yubuc, "°", 1)
        ]
      },
      %{
        id: "phase-active-energy",
        title: "Per-Phase Active Energy",
        description: "Per-phase active energy accumulators",
        registers: [
          register("epa", "Phase A Active", reading.epa, "kWh", 2),
          register("epb", "Phase B Active", reading.epb, "kWh", 2),
          register("epc", "Phase C Active", reading.epc, "kWh", 2)
        ]
      },
      %{
        id: "phase-import-energy",
        title: "Per-Phase Consumption Energy",
        description: "Per-phase bidirectional active energy consumed",
        registers: [
          register("epa_c", "Phase A Consumed", reading.epa_c, "kWh", 2),
          register("epb_c", "Phase B Consumed", reading.epb_c, "kWh", 2),
          register("epc_c", "Phase C Consumed", reading.epc_c, "kWh", 2)
        ]
      },
      %{
        id: "phase-export-energy",
        title: "Per-Phase Injected Energy",
        description: "Per-phase bidirectional active energy injected",
        registers: [
          register("epa_g", "Phase A Injected", reading.epa_g, "kWh", 2),
          register("epb_g", "Phase B Injected", reading.epb_g, "kWh", 2),
          register("epc_g", "Phase C Injected", reading.epc_g, "kWh", 2)
        ]
      },
      %{
        id: "reactive-energy",
        title: "Reactive Energy",
        description: "Per-phase and total reactive energy accumulators",
        registers: [
          register("eqa", "Phase A Reactive", reading.eqa, "kvarh", 2),
          register("eqb", "Phase B Reactive", reading.eqb, "kvarh", 2),
          register("eqc", "Phase C Reactive", reading.eqc, "kvarh", 2),
          register("eqt", "Total Reactive", reading.eqt, "kvarh", 2)
        ]
      }
    ]
    |> Enum.filter(fn group ->
      Enum.any?(group.registers, &(not is_nil(&1.value)))
    end)
    |> Enum.map(fn group ->
      populated = Enum.count(group.registers, &(not is_nil(&1.value)))
      Map.put(group, :populated_count, populated)
    end)
  end

  defp register(code, label, value, unit, decimals) do
    %{
      code: code,
      label: label,
      value: value,
      unit: unit,
      decimals: decimals
    }
  end

  @doc """
  Serializes a `Reading` into a compact chart datum for LiveView `push_event`.
  """
  def reading_to_point(%Reading{} = reading) do
    %{
      t: DateTime.to_unix(reading.inserted_at, :millisecond),
      pt: reading.pt,
      pa: reading.pa,
      pb: reading.pb,
      pc: reading.pc,
      qt: reading.qt,
      uarms: reading.uarms,
      ubrms: reading.ubrms,
      ucrms: reading.ucrms,
      iarms: reading.iarms,
      ibrms: reading.ibrms,
      icrms: reading.icrms,
      itrms: reading.itrms,
      pfa: reading.pfa,
      pfb: reading.pfb,
      pfc: reading.pfc,
      pft: reading.pft
    }
  end

  @doc """
  Formats a nullable float with fixed decimal precision, or `"—"` when nil.
  """
  def format_number(nil, _decimals), do: "—"

  def format_number(val, decimals) when is_number(val) and is_integer(decimals) do
    :erlang.float_to_binary(val * 1.0, decimals: decimals)
  end

  @doc """
  Formats active power in W or kW automatically for crisp readability.
  Returns `{formatted_value, unit}`.
  """
  def format_power(nil), do: {"—", "W"}

  def format_power(val) when is_number(val) do
    if abs(val) >= 1000.0 do
      {format_number(val / 1000.0, 2), "kW"}
    else
      {format_number(val, 1), "W"}
    end
  end

  @doc """
  Formats reactive power in VAr or kVAr with explicit `+` / `-` sign,
  preserving the meter's raw signed reactive power polarity.
  """
  def format_reactive_power(nil), do: {"—", "VAr"}

  def format_reactive_power(val) when is_number(val) do
    {magnitude, unit} =
      if abs(val) >= 1000.0 do
        {format_number(abs(val) / 1000.0, 2), "kVAr"}
      else
        {format_number(abs(val), 1), "VAr"}
      end

    signed =
      cond do
        val > 0 -> "+#{magnitude}"
        val < 0 -> "-#{magnitude}"
        true -> magnitude
      end

    {signed, unit}
  end

  @doc """
  Formats apparent power in VA or kVA.
  """
  def format_apparent_power(nil), do: {"—", "VA"}

  def format_apparent_power(val) when is_number(val) do
    if abs(val) >= 1000.0 do
      {format_number(val / 1000.0, 2), "kVA"}
    else
      {format_number(val, 1), "VA"}
    end
  end

  @doc """
  Formats a UTC DateTime as `HH:MM:SS UTC` and date when older than today.
  """
  def format_timestamp(nil), do: "No readings yet"

  def format_timestamp(%DateTime{} = dt) do
    Calendar.strftime(dt, "%Y-%m-%d %H:%M:%S UTC")
  end
end
