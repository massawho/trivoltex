defmodule TrivoltexWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use TrivoltexWeb, :html

  embed_templates "layouts/*"

  @doc """
  Renders the Trivoltex application shell.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :active_nav, :atom,
    default: nil,
    doc: "active primary navigation section (:dashboard | :devices)"

  attr :wide, :boolean, default: false, doc: "uses the wide telemetry canvas container when true"

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col bg-[var(--tv-canvas)] text-[var(--tv-ink)]">
      <header class="sticky top-0 z-40 h-14 border-b border-[var(--tv-rail-border)] bg-[var(--tv-rail-bg)] text-[var(--tv-rail-ink)]">
        <div class="mx-auto flex h-full max-w-[1440px] items-center justify-between gap-2 px-3 sm:gap-4 sm:px-6 lg:px-8">
          <div class="flex min-w-0 items-center gap-2 sm:gap-6">
            <.link
              navigate={~p"/"}
              class="flex shrink-0 items-center gap-2 text-[var(--tv-rail-ink)] hover:opacity-90 transition-opacity"
            >
              <span class="flex size-8 shrink-0 items-center justify-center rounded-lg border border-[#242a31] bg-[#080c10] text-[#2c9bf3]">
                <svg viewBox="0 0 24 24" fill="none" class="size-4" aria-hidden="true">
                  <path
                    d="M3 15.5c2.2-6 4.4-6 6.6 0s4.4 6 6.6 0"
                    stroke="currentColor"
                    stroke-width="2"
                    stroke-linecap="round"
                  />
                  <path
                    d="M7.8 8.5c2.2 6 4.4 6 6.6 0s4.4-6 6.6 0"
                    stroke="currentColor"
                    stroke-opacity="0.48"
                    stroke-width="1.75"
                    stroke-linecap="round"
                  />
                </svg>
              </span>
              <span class="text-sm font-semibold tracking-[-0.02em] sm:text-[15px]">Trivoltex</span>
            </.link>

            <nav aria-label="Primary" class="flex items-center gap-0.5 sm:gap-1">
              <.link
                navigate={~p"/"}
                class={[
                  "inline-flex items-center gap-1.5 rounded-md px-2 py-1.5 text-xs font-medium transition-colors duration-150 sm:px-3 sm:text-sm",
                  if(@active_nav == :dashboard,
                    do: "bg-white/12 text-white",
                    else:
                      "text-[var(--tv-rail-muted)] hover:bg-[var(--tv-rail-hover)] hover:text-white"
                  )
                ]}
              >
                <.icon name="hero-bolt-micro" class="hidden size-4 sm:inline-block" />
                <span>Telemetry</span>
              </.link>

              <.link
                navigate={~p"/devices"}
                class={[
                  "inline-flex items-center gap-1.5 rounded-md px-2 py-1.5 text-xs font-medium transition-colors duration-150 sm:px-3 sm:text-sm",
                  if(@active_nav == :devices,
                    do: "bg-white/12 text-white",
                    else:
                      "text-[var(--tv-rail-muted)] hover:bg-[var(--tv-rail-hover)] hover:text-white"
                  )
                ]}
              >
                <.icon name="hero-cpu-chip-micro" class="hidden size-4 sm:inline-block" />
                <span>Devices</span>
              </.link>
            </nav>
          </div>

          <div class="flex shrink-0 items-center gap-2 sm:gap-3">
            <.theme_toggle />
          </div>
        </div>
      </header>

      <main class={[
        "flex-1",
        if(@wide,
          do: "mx-auto w-full max-w-[1440px] px-4 py-5 sm:px-6 lg:px-8",
          else: "mx-auto w-full max-w-5xl px-4 py-8 sm:px-6 lg:px-8"
        )
      ]}>
        {render_slot(@inner_block)}
      </main>

      <.flash_group flash={@flash} />
    </div>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("Connection lost")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3.5 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Telemetry stream interrupted")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3.5 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides system, light, and dark theme switcher built with pure Tailwind CSS.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div
      role="group"
      aria-label="Color theme"
      class="relative inline-grid grid-cols-3 items-center rounded-md border border-[var(--tv-rail-border)] bg-[#0b111b] p-0.5"
    >
      <div class={[
        "pointer-events-none absolute top-0.5 bottom-0.5 w-[calc((100%-4px)/3)] rounded-[4px] bg-white/15 transition-transform duration-150 ease-out",
        "left-0.5",
        "[[data-theme-source=user][data-theme=light]_&]:translate-x-full",
        "[[data-theme-source=user][data-theme=dark]_&]:translate-x-[200%]"
      ]} />

      <button
        type="button"
        id="theme-toggle-system"
        aria-label="Use system theme"
        title="System theme"
        class="relative z-10 flex h-7 w-7 sm:w-8 cursor-pointer items-center justify-center rounded-[4px] text-[var(--tv-rail-muted)] hover:text-white [[data-theme-source=system]_&]:text-white transition-colors"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4" />
      </button>

      <button
        type="button"
        id="theme-toggle-light"
        aria-label="Use light theme"
        title="Light theme"
        class="relative z-10 flex h-7 w-7 sm:w-8 cursor-pointer items-center justify-center rounded-[4px] text-[var(--tv-rail-muted)] hover:text-white [[data-theme-source=user][data-theme=light]_&]:text-white transition-colors"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4" />
      </button>

      <button
        type="button"
        id="theme-toggle-dark"
        aria-label="Use dark theme"
        title="Dark theme"
        class="relative z-10 flex h-7 w-7 sm:w-8 cursor-pointer items-center justify-center rounded-[4px] text-[var(--tv-rail-muted)] hover:text-white [[data-theme-source=user][data-theme=dark]_&]:text-white transition-colors"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4" />
      </button>
    </div>
    """
  end
end
