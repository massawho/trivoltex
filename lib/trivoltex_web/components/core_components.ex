defmodule TrivoltexWeb.CoreComponents do
  @moduledoc """
  Provides core UI components built with pure Tailwind CSS.
  """
  use Phoenix.Component
  use Gettext, backend: TrivoltexWeb.Gettext

  alias Phoenix.LiveView.JS

  @doc """
  Renders flash notices.
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role="alert"
      class="fixed top-16 right-4 z-50 w-80 sm:w-96 max-w-[calc(100vw-2rem)]"
      {@rest}
    >
      <div class={[
        "flex items-start gap-3 rounded-lg border px-4 py-3 text-sm shadow-lg transition-colors",
        @kind == :info &&
          "border-[var(--tv-import-border)] bg-[var(--tv-surface)] text-[var(--tv-ink)]",
        @kind == :error &&
          "border-[var(--tv-danger-border)] bg-[var(--tv-surface)] text-[var(--tv-ink)]"
      ]}>
        <.icon
          :if={@kind == :info}
          name="hero-information-circle-mini"
          class="mt-0.5 size-5 shrink-0 text-[var(--tv-import)]"
        />
        <.icon
          :if={@kind == :error}
          name="hero-exclamation-circle-mini"
          class="mt-0.5 size-5 shrink-0 text-[var(--tv-danger)]"
        />
        <div class="min-w-0 flex-1">
          <p :if={@title} class="font-semibold text-[var(--tv-ink)]">{@title}</p>
          <p class="text-[var(--tv-ink-secondary)]">{msg}</p>
        </div>
        <button
          type="button"
          class="shrink-0 cursor-pointer rounded p-0.5 text-[var(--tv-ink-muted)] hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)] transition-colors"
          aria-label={gettext("close")}
        >
          <.icon name="hero-x-mark-mini" class="size-4" />
        </button>
      </div>
    </div>
    """
  end

  @doc """
  Renders a button with navigation support.
  """
  attr :rest, :global, include: ~w(href navigate patch method download name value disabled)
  attr :class, :any
  attr :variant, :string, values: ~w(primary)
  slot :inner_block, required: true

  def button(%{rest: rest} = assigns) do
    variants = %{
      "primary" =>
        "border-transparent bg-[var(--tv-accent)] text-white hover:bg-[var(--tv-accent-hover)] dark:text-[#080c12]",
      nil =>
        "border-[var(--tv-border)] bg-[var(--tv-surface)] text-[var(--tv-ink)] hover:bg-[var(--tv-surface-subtle)]"
    }

    assigns =
      assign_new(assigns, :class, fn ->
        [
          "inline-flex cursor-pointer items-center justify-center gap-1.5 rounded-md border px-3.5 py-2 text-sm font-medium transition-colors duration-150 disabled:cursor-not-allowed disabled:opacity-50",
          Map.fetch!(variants, assigns[:variant])
        ]
      end)

    if rest[:href] || rest[:navigate] || rest[:patch] do
      ~H"""
      <.link class={@class} {@rest}>
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button class={@class} {@rest}>
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  @doc """
  Renders an input with label and error messages.
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local email file month number password
               search select tel text textarea time url week hidden)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: nil, doc: "the input class to use over defaults"
  attr :error_class, :any, default: nil, doc: "the input error class to use over defaults"

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class="mb-4">
      <label for={@id} class="inline-flex items-center gap-2 text-sm text-[var(--tv-ink)]">
        <input
          type="hidden"
          name={@name}
          value="false"
          disabled={@rest[:disabled]}
          form={@rest[:form]}
        />
        <input
          type="checkbox"
          id={@id}
          name={@name}
          value="true"
          checked={@checked}
          class={
            @class ||
              "size-4 rounded border-[var(--tv-border-strong)] bg-[var(--tv-surface)] text-[var(--tv-accent)]"
          }
          {@rest}
        />
        <span>{@label}</span>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class="mb-4">
      <label for={@id} class="block">
        <span :if={@label} class="mb-1.5 block text-sm font-medium text-[var(--tv-ink)]">
          {@label}
        </span>
        <select
          id={@id}
          name={@name}
          class={[
            @class ||
              "block w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface)] px-3 py-2 text-sm text-[var(--tv-ink)] focus:border-[var(--tv-accent)] focus:outline-none",
            @errors != [] && (@error_class || "border-[var(--tv-danger)]")
          ]}
          multiple={@multiple}
          {@rest}
        >
          <option :if={@prompt} value="">{@prompt}</option>
          {Phoenix.HTML.Form.options_for_select(@options, @value)}
        </select>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div class="mb-4">
      <label for={@id} class="block">
        <span :if={@label} class="mb-1.5 block text-sm font-medium text-[var(--tv-ink)]">
          {@label}
        </span>
        <textarea
          id={@id}
          name={@name}
          class={[
            @class ||
              "block min-h-[88px] w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface)] px-3 py-2 text-sm text-[var(--tv-ink)] placeholder:text-[var(--tv-ink-muted)] focus:border-[var(--tv-accent)] focus:outline-none",
            @errors != [] && (@error_class || "border-[var(--tv-danger)]")
          ]}
          {@rest}
        >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(assigns) do
    ~H"""
    <div class="mb-4">
      <label for={@id} class="block">
        <span :if={@label} class="mb-1.5 block text-sm font-medium text-[var(--tv-ink)]">
          {@label}
        </span>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={[
            @class ||
              "block w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface)] px-3 py-2 text-sm text-[var(--tv-ink)] placeholder:text-[var(--tv-ink-muted)] focus:border-[var(--tv-accent)] focus:outline-none",
            @errors != [] && (@error_class || "border-[var(--tv-danger)]")
          ]}
          {@rest}
        />
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  defp error(assigns) do
    ~H"""
    <p class="mt-1.5 flex items-center gap-1.5 text-xs font-medium text-[var(--tv-danger)]">
      <.icon name="hero-exclamation-circle-mini" class="size-4 shrink-0" />
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  Renders a header with title.
  """
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={[
      @actions != [] && "flex flex-wrap items-center justify-between gap-4",
      "mb-6 border-b border-[var(--tv-border)] pb-4"
    ]}>
      <div>
        <h1 class="text-xl font-semibold tracking-[-0.02em] text-[var(--tv-ink)]">
          {render_slot(@inner_block)}
        </h1>
        <p :if={@subtitle != []} class="mt-1 text-sm text-[var(--tv-ink-secondary)]">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div class="flex flex-none items-center gap-2">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc """
  Renders a data table with pure Tailwind styling.
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil, doc: "the function for generating the row id"
  attr :row_click, :any, default: nil, doc: "the function for handling phx-click on each row"

  attr :row_item, :any,
    default: &Function.identity/1,
    doc: "the function for mapping each row before calling the :col and :action slots"

  slot :col, required: true do
    attr :label, :string
  end

  slot :action, doc: "the slot for showing user actions in the last table column"

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    ~H"""
    <div class="overflow-x-auto rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)]">
      <table class="min-w-full divide-y divide-[var(--tv-border)] text-left text-sm">
        <thead class="bg-[var(--tv-surface-subtle)] text-xs font-semibold uppercase tracking-wider text-[var(--tv-ink-muted)]">
          <tr>
            <th :for={col <- @col} class="px-4 py-3">{col[:label]}</th>
            <th :if={@action != []} class="px-4 py-3 text-right">
              <span class="sr-only">{gettext("Actions")}</span>
            </th>
          </tr>
        </thead>
        <tbody
          id={@id}
          phx-update={is_struct(@rows, Phoenix.LiveView.LiveStream) && "stream"}
          class="divide-y divide-[var(--tv-border)]"
        >
          <tr
            :for={row <- @rows}
            id={@row_id && @row_id.(row)}
            class="hover:bg-[var(--tv-surface-subtle)]/60 transition-colors"
          >
            <td
              :for={col <- @col}
              phx-click={@row_click && @row_click.(row)}
              class={["px-4 py-3 text-[var(--tv-ink)]", @row_click && "hover:cursor-pointer"]}
            >
              {render_slot(col, @row_item.(row))}
            </td>
            <td :if={@action != []} class="w-0 whitespace-nowrap px-4 py-3 text-right font-medium">
              <div class="inline-flex items-center gap-4 text-[var(--tv-accent)]">
                <%= for action <- @action do %>
                  {render_slot(action, @row_item.(row))}
                <% end %>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  @doc """
  Renders a data list.
  """
  slot :item, required: true do
    attr :title, :string, required: true
  end

  def list(assigns) do
    ~H"""
    <dl class="divide-y divide-[var(--tv-border)] rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)]">
      <div
        :for={item <- @item}
        class="grid grid-cols-1 gap-1 px-4 py-3 sm:grid-cols-4 sm:gap-4"
      >
        <dt class="text-xs font-semibold uppercase tracking-wider text-[var(--tv-ink-muted)]">
          {item.title}
        </dt>
        <dd class="text-sm text-[var(--tv-ink)] sm:col-span-3">{render_slot(item)}</dd>
      </div>
    </dl>
    """
  end

  @doc """
  Renders a Heroicon.
  """
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all ease-out duration-200",
         "opacity-0 translate-y-2 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 150,
      transition:
        {"transition-all ease-in duration-150", "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-2 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    if count = opts[:count] do
      Gettext.dngettext(TrivoltexWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(TrivoltexWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end
end
