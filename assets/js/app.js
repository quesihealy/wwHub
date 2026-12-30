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

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import topbar from "../vendor/topbar"

let csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const FAVORITES_KEY = "wwhub:favorites"
const NEARBY_KEY = "wwhub:nearby"

const load = (key, fallback) => {
  try { return JSON.parse(localStorage.getItem(key)) || fallback } catch (_e) { return fallback }
}
const save = (key, value) => {
  try { localStorage.setItem(key, JSON.stringify(value)) } catch (_e) {}
}

let Hooks = {}

// Favorites and "near me" settings live in the browser; the LiveView asks to
// load and save them, and asks for the browser's location when needed.
Hooks.Prefs = {
  mounted() {
    let nearby = load(NEARBY_KEY, {})
    this.pushEvent("load_prefs", {ids: load(FAVORITES_KEY, []), ...nearby})
    this.handleEvent("save_favorites", ({ids}) => save(FAVORITES_KEY, ids))
    this.handleEvent("save_nearby", (nearby) => save(NEARBY_KEY, nearby))
    this.handleEvent("request_location", () => this.locate())
  },
  locate() {
    if (!navigator.geolocation) {
      this.pushEvent("location_error", {message: "This browser can't share its location"})
      return
    }
    navigator.geolocation.getCurrentPosition(
      ({coords}) => this.pushEvent("location", {lat: coords.latitude, lon: coords.longitude}),
      (err) => this.pushEvent("location_error", {
        message: err.code === err.PERMISSION_DENIED
          ? "Location access was blocked. Enter a town or ZIP instead"
          : "Your device couldn't determine its location. Check that Location Services and Wi-Fi are on, or enter a town or ZIP"
      }),
      {maximumAge: 10 * 60 * 1000, timeout: 15000}
    )
  }
}

// Render an ISO timestamp in the viewer's own timezone.
Hooks.LocalTime = {
  mounted() { this.format() },
  updated() { this.format() },
  format() {
    let ts = this.el.dataset.ts
    if (!ts) return
    this.el.textContent = new Date(ts).toLocaleString([], {weekday: "short", hour: "numeric", minute: "2-digit"})
  }
}

let liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: Hooks
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

