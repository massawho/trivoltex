// Keyboard shortcut + focus helper for the scalable device switcher popover.
// Pressing Cmd/Ctrl+K or "/" (when not typing in an input) opens the switcher;
// Escape closes it cleanly.

export const DeviceSwitcher = {
  mounted() {
    this.onKeyDown = (e) => {
      const tag = document.activeElement?.tagName?.toLowerCase()
      const isTyping = tag === "input" || tag === "textarea" || tag === "select"

      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
        e.preventDefault()
        this.pushEvent("toggle_device_switcher", { open: true })
        return
      }

      if (!isTyping && e.key === "/") {
        e.preventDefault()
        this.pushEvent("toggle_device_switcher", { open: true })
        return
      }

      if (e.key === "Escape" && this.el.dataset.open === "true") {
        e.preventDefault()
        this.pushEvent("toggle_device_switcher", { open: false })
      }
    }

    window.addEventListener("keydown", this.onKeyDown)
  },

  updated() {
    if (this.el.dataset.open === "true") {
      const input = this.el.querySelector("#device-search-input")
      if (input && document.activeElement !== input) {
        requestAnimationFrame(() => input.focus())
      }
    }
  },

  destroyed() {
    window.removeEventListener("keydown", this.onKeyDown)
  },
}
