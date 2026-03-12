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
    this.mediaStream = null
    this.audioContext = null
    this.sourceNode = null
    this.processorNode = null
    this.monitorGain = null
    this.captureTimer = null
    this.audioChunks = []
    this.capturedFrames = 0
    this.isCapturing = false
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
    const recording = this.isCapturing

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
    if (this.isCapturing) {
      this.pauseCapture()
    } else {
      this.startCapture()
    }
  },

  startCapture() {
    if (this.isCapturing) return

    if (!(window.AudioContext || window.webkitAudioContext) || !navigator.mediaDevices?.getUserMedia) {
      this.pushEvent("publisher_status", {state: "error", message: "Audio capture is not available on this device."})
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
      const AudioContextClass = window.AudioContext || window.webkitAudioContext
      this.audioContext = new AudioContextClass()
      this.sourceNode = this.audioContext.createMediaStreamSource(this.mediaStream)
      this.processorNode = this.audioContext.createScriptProcessor(4096, 1, 1)
      this.monitorGain = this.audioContext.createGain()
      this.monitorGain.gain.value = 0

      this.processorNode.onaudioprocess = event => {
        const input = event.inputBuffer.getChannelData(0)
        this.audioChunks.push(new Float32Array(input))
        this.capturedFrames += input.length
      }

      this.sourceNode.connect(this.processorNode)
      this.processorNode.connect(this.monitorGain)
      this.monitorGain.connect(this.audioContext.destination)

      this.captureTimer = window.setInterval(() => {
        this.flushAudioChunk()
      }, this.chunkDurationMs)

      this.isCapturing = true
      this.pushEvent("publisher_status", {state: "capturing", message: "Live microphone streaming is active."})
      this.syncState()
    } catch (_error) {
      this.pushEvent("publisher_status", {state: "error", message: "Microphone permission was denied."})
      this.teardownCapture()
    }
  },

  flushAudioChunk() {
    if (!this.channel || !this.audioContext || this.capturedFrames === 0) return

    const samples = mergeAudioChunks(this.audioChunks, this.capturedFrames)
    const wav = encodeWav(samples, this.audioContext.sampleRate)
    const durationMs = Math.round((samples.length / this.audioContext.sampleRate) * 1000)

    this.audioChunks = []
    this.capturedFrames = 0

    this.channel.push("audio_chunk", {
      payload: arrayBufferToBase64(wav),
      mime_type: "audio/wav",
      duration_ms: durationMs,
    })
  },

  pauseCapture() {
    if (this.isCapturing) {
      this.flushAudioChunk()
    }

    this.teardownCapture()

    if (this.channel) {
      this.channel.leave()
    }

    if (this.socketConnection) {
      this.socketConnection.disconnect()
    }

    this.channel = null
    this.socketConnection = null
    this.pushEvent("publisher_status", {state: "paused", message: "Transcription is paused. Start again to resume streaming."})
    this.syncState()
  },

  teardownCapture() {
    if (this.captureTimer) {
      window.clearInterval(this.captureTimer)
      this.captureTimer = null
    }

    if (this.processorNode) {
      this.processorNode.disconnect()
      this.processorNode.onaudioprocess = null
    }

    if (this.sourceNode) {
      this.sourceNode.disconnect()
    }

    if (this.monitorGain) {
      this.monitorGain.disconnect()
    }

    if (this.audioContext) {
      this.audioContext.close()
    }

    if (this.mediaStream) {
      this.mediaStream.getTracks().forEach(track => track.stop())
    }

    this.audioContext = null
    this.sourceNode = null
    this.processorNode = null
    this.monitorGain = null
    this.mediaStream = null
    this.audioChunks = []
    this.capturedFrames = 0
    this.isCapturing = false
  },

  teardown() {
    this.pauseCapture()
    this.toggleButton?.removeEventListener("click", this.toggleCapture)
  },
}

function mergeAudioChunks(chunks, totalFrames) {
  const merged = new Float32Array(totalFrames)
  let offset = 0

  chunks.forEach(chunk => {
    merged.set(chunk, offset)
    offset += chunk.length
  })

  return merged
}

function encodeWav(samples, sampleRate) {
  const buffer = new ArrayBuffer(44 + samples.length * 2)
  const view = new DataView(buffer)

  writeAscii(view, 0, "RIFF")
  view.setUint32(4, 36 + samples.length * 2, true)
  writeAscii(view, 8, "WAVE")
  writeAscii(view, 12, "fmt ")
  view.setUint32(16, 16, true)
  view.setUint16(20, 1, true)
  view.setUint16(22, 1, true)
  view.setUint32(24, sampleRate, true)
  view.setUint32(28, sampleRate * 2, true)
  view.setUint16(32, 2, true)
  view.setUint16(34, 16, true)
  writeAscii(view, 36, "data")
  view.setUint32(40, samples.length * 2, true)

  let offset = 44
  samples.forEach(sample => {
    const clipped = Math.max(-1, Math.min(1, sample))
    const value = clipped < 0 ? clipped * 0x8000 : clipped * 0x7FFF
    view.setInt16(offset, value, true)
    offset += 2
  })

  return buffer
}

function writeAscii(view, offset, text) {
  for (let index = 0; index < text.length; index += 1) {
    view.setUint8(offset + index, text.charCodeAt(index))
  }
}

function arrayBufferToBase64(buffer) {
  const bytes = new Uint8Array(buffer)
  let binary = ""

  bytes.forEach(byte => {
    binary += String.fromCharCode(byte)
  })

  return btoa(binary)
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
