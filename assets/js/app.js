// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/teacher_assistant"
import topbar from "../vendor/topbar"
import {PhotoStudio} from "./hooks/photo_studio"
import {ExamCard, ExamPhotos} from "./hooks/exam_photos"
import {DirtyForm} from "./hooks/dirty_form"
import {ScrollActiveTab} from "./hooks/scroll_active_tab"
import {TimetableDrop} from "./hooks/timetable_drop"
import {MemberProfileTabs} from "./hooks/member_profile_tabs"
import {RollDraft} from "./hooks/roll_draft"
import {QuickEntry} from "./hooks/quick_entry"

const setTheme = (theme) => {
  if (theme === "system") {
    localStorage.removeItem("phx:theme")
    document.documentElement.removeAttribute("data-theme")
  } else {
    localStorage.setItem("phx:theme", theme)
    document.documentElement.setAttribute("data-theme", theme)
  }
}

if (!document.documentElement.hasAttribute("data-theme")) {
  setTheme(localStorage.getItem("phx:theme") || "system")
}

window.addEventListener("storage", (e) => e.key === "phx:theme" && setTheme(e.newValue || "system"))
window.addEventListener("phx:set-theme", (e) => setTheme(e.target.dataset.phxTheme))

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {
    ...colocatedHooks,
    PhotoStudio,
    ExamCard,
    ExamPhotos,
    DirtyForm,
    ScrollActiveTab,
    TimetableDrop,
    RollDraft,
    QuickEntry,
    MemberProfileTabs,
  },
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
// The phone « Plus » sheet is a native popover. Browsers without the popover API
// (Chrome before 114, older Huawei and Honor browsers) get the same behaviour from a
// class: its buttons toggle `.is-open`, a tap outside or Escape closes it (app.css
// hides it there unless open).
const nativePopover = Object.prototype.hasOwnProperty.call(HTMLElement.prototype, "popover")

const closePopovers = () =>
  document.querySelectorAll("[popover]").forEach(p => {
    if (!nativePopover) p.classList.remove("is-open")
    else if (p.matches(":popover-open")) p.hidePopover()
  })

if (!nativePopover) {
  document.addEventListener("click", e => {
    const toggle = e.target.closest("[popovertarget]")
    const sheet = toggle && document.getElementById(toggle.getAttribute("popovertarget"))

    if (sheet) {
      const action = toggle.getAttribute("popovertargetaction") || "toggle"
      const open = action === "show" || (action === "toggle" && !sheet.classList.contains("is-open"))
      closePopovers()
      sheet.classList.toggle("is-open", open)
    } else if (!e.target.closest("[popover]")) {
      closePopovers()
    }
  })
  document.addEventListener("keydown", e => e.key === "Escape" && closePopovers())
}

// Close it when a link in it navigates.
window.addEventListener("phx:page-loading-start", closePopovers)
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// The landing's phone menu is a native <details>: a link in it closes it, so the
// section it jumps to is not left under the open menu (it still works without JS).
document.addEventListener("click", (event) => {
  event.target.closest?.("details[data-close-on-link] a")?.closest("details")?.removeAttribute("open")
})

// Members page: copy the target's text (the temporary password, the selected
// numbers…) or `detail.text`. With `detail.status`, the id of a live region, say
// there whether it worked (`detail.success`, else `detail.failure`, a denial too).
window.addEventListener("phx:copy", async (event) => {
  const {text, status, success, failure} = event.detail || {}
  const say = (message) => {
    const region = status && document.getElementById(status)
    if (region?.isConnected && message) region.textContent = message
  }
  try {
    if (!navigator.clipboard) throw new Error("no clipboard")
    await navigator.clipboard.writeText(text ?? event.target.textContent.trim())
    say(success)
  } catch {
    say(failure)
  }
})

// Bring an element into view, e.g. a form a row's « Modifier » just filled further
// down the page: JS.dispatch("phx:reveal", to: "#holiday-form"). Dropping focus
// closes the « ⋯ » menu the click came from (a daisyUI dropdown stays open while
// focused).
window.addEventListener("phx:reveal", (event) => {
  document.activeElement?.blur()
  const smooth = !window.matchMedia("(prefers-reduced-motion: reduce)").matches
  event.target.scrollIntoView({behavior: smooth ? "smooth" : "auto", block: "start"})
})

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}
