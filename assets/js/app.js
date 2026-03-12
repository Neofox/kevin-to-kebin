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
import {hooks as colocatedHooks} from "phoenix-colocated/kebin"
import topbar from "../vendor/topbar"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")

const MeetingPublisher = {
  mounted() {
    this.mediaRecorder = null
    this.mediaStream = null
    this.channel = null
    this.socketConnection = null
    this.chunkDurationMs = 1800
    this.toggleButton = this.el.querySelector("[data-action='toggle-capture']")
    this.label = this.el.querySelector("[data-role='capture-label']")

    this.toggleCapture = this.toggleCapture.bind(this)
    this.startCapture = this.startCapture.bind(this)
    this.pauseCapture = this.pauseCapture.bind(this)

    this.toggleButton?.addEventListener("click", this.toggleCapture)
    this.syncState()
  },

  updated() {
    this.syncState()
  },

  destroyed() {
    this.teardown()
  },

  syncState() {
    const active = this.el.dataset.isPublisher === "true" && this.el.dataset.meetingStatus === "live"
    const recording = this.mediaRecorder?.state === "recording"

    if (this.toggleButton) {
      this.toggleButton.disabled = !active
      this.toggleButton.dataset.recording = recording ? "true" : "false"
    }

    if (this.label) {
      this.label.textContent = !active
        ? (this.el.dataset.meetingStatus === "ended" ? "Meeting closed" : "Viewer mode")
        : (recording ? "Pause transcription" : "Start transcription")
    }

    if (!active && recording) {
      this.pauseCapture()
    }
  },

  toggleCapture() {
    if (this.mediaRecorder?.state === "recording") {
      this.pauseCapture()
    } else {
      this.startCapture()
    }
  },

  startCapture() {
    if (this.mediaRecorder?.state === "recording") return

    if (!window.MediaRecorder || !navigator.mediaDevices?.getUserMedia) {
      this.pushEvent("publisher_status", {state: "error", message: "MediaRecorder is not available on this device."})
      return
    }

    const socket = new Socket("/socket", {params: {_csrf_token: csrfToken}})
    socket.connect()
    this.socketConnection = socket

    const channel = socket.channel(`audio:${this.el.dataset.meetingId}`, {})
    this.channel = channel

    channel.join()
      .receive("ok", () => {
        channel.push("claim_publisher", {
          client_id: this.el.dataset.clientId,
          publisher_key: this.el.dataset.publisherKey,
        })
          .receive("ok", () => this.beginRecording())
          .receive("error", ({reason}) => {
            this.pushEvent("publisher_status", {
              state: "error",
              message: reason === "publisher_taken"
                ? "Another device is already publishing for this meeting."
                : reason === "not_publisher"
                  ? "This page is not allowed to publish for the meeting."
                : "Could not claim publisher role."
            })
            this.teardown()
          })
      })
      .receive("error", () => {
        this.pushEvent("publisher_status", {state: "error", message: "Could not connect the microphone uplink."})
        this.teardown()
      })
  },

  async beginRecording() {
    try {
      this.mediaStream = await navigator.mediaDevices.getUserMedia({audio: true})
      const mimeType = MediaRecorder.isTypeSupported("audio/webm;codecs=opus") ? "audio/webm;codecs=opus" : "audio/webm"
      this.mediaRecorder = new MediaRecorder(this.mediaStream, {mimeType})
      this.mediaRecorder.addEventListener("dataavailable", async event => {
        if (!event.data || event.data.size === 0 || !this.channel) return
        const payload = await this.blobToBase64(event.data)
        this.channel.push("audio_chunk", {
          payload,
          mime_type: event.data.type,
          duration_ms: this.chunkDurationMs,
        })
      })
      this.mediaRecorder.start(this.chunkDurationMs)
      this.pushEvent("publisher_status", {state: "capturing", message: "Live microphone streaming is active."})
      this.syncState()
    } catch (_error) {
      this.pushEvent("publisher_status", {state: "error", message: "Microphone permission was denied."})
      this.teardown()
    }
  },

  pauseCapture() {
    if (this.mediaRecorder && this.mediaRecorder.state !== "inactive") {
      this.mediaRecorder.stop()
    }

    if (this.mediaStream) {
      this.mediaStream.getTracks().forEach(track => track.stop())
    }

    if (this.channel) {
      this.channel.leave()
    }

    if (this.socketConnection) {
      this.socketConnection.disconnect()
    }

    this.mediaRecorder = null
    this.mediaStream = null
    this.channel = null
    this.socketConnection = null
    this.pushEvent("publisher_status", {state: "paused", message: "Transcription is paused. Start again to resume streaming."})
    this.syncState()
  },

  teardown() {
    this.pauseCapture()
    this.toggleButton?.removeEventListener("click", this.toggleCapture)
  },

  async blobToBase64(blob) {
    const buffer = await blob.arrayBuffer()
    const bytes = new Uint8Array(buffer)
    let binary = ""
    bytes.forEach(byte => { binary += String.fromCharCode(byte) })
    return btoa(binary)
  }
}

const CopyMeetingId = {
  mounted() {
    this.copyButton = this.el.querySelector("[data-action='copy-id']")
    this.copy = this.copy.bind(this)
    this.copyButton?.addEventListener("click", this.copy)
  },

  destroyed() {
    this.copyButton?.removeEventListener("click", this.copy)
  },

  async copy() {
    const value = this.el.dataset.copyValue

    try {
      await navigator.clipboard.writeText(value)
      this.copyButton.textContent = "Copied"
      window.setTimeout(() => {
        if (this.copyButton) this.copyButton.textContent = "Copy"
      }, 1200)
    } catch (_error) {
      this.copyButton.textContent = value
    }
  }
}

const hooks = {
  ...colocatedHooks,
  MeetingPublisher,
  CopyMeetingId,
}

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks,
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
    window.addEventListener("keyup", _e => keyDown = null)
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
