#!/bin/bash
# TubeLover – a lightweight YouTube window for macOS, with a built-in "Record" button.
# Usage: open Terminal and run:  bash ~/Downloads/install.sh
#
# Built and tested on macOS 12 Monterey.
# It may also work on newer macOS versions (13 Ventura and later), but this has NOT been tested yet.
#
# Copyright (c) 2026 TubeLover contributors – MIT License (see LICENSE).
# Not affiliated with, endorsed or sponsored by YouTube or Google.

set -e
APP_NAME="TubeLover"
EXEC_NAME="TubeLover"
VERSION="1.2"

echo "== Installing $APP_NAME $VERSION =="

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
  echo ""
  echo "Apple's free 'Command Line Tools' are required."
  echo "A window will open – click 'Install' and wait for it to finish,"
  echo "then run this same command again."
  xcode-select --install || true
  exit 1
fi

WORK="$(mktemp -d)"
APP="$WORK/$APP_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# ---------- 1. App source code ----------
cat > "$WORK/main.swift" <<'SWIFT'
import Cocoa
import WebKit
import AVFoundation
import CoreAudio
import CoreMedia
#if compiler(>=5.8)
import ScreenCaptureKit
#endif

// Recording engines:
//  • macOS 12 Monterey  -> "classic" engine: AVCaptureScreenInput + BlackHole for sound (tested)
//  • macOS 13 and later -> "modern" engine: ScreenCaptureKit, records sound directly (untested)

let appName = "TubeLover"
let homeURL = URL(string: "https://www.youtube.com")!
let safariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.6 Safari/605.1.15"

// Only these domains open inside the app. Everything else opens in the default browser.
let allowedDomains = ["youtube.com", "youtu.be", "youtube-nocookie.com", "ytimg.com",
                      "googlevideo.com", "google.com", "gstatic.com",
                      "googleusercontent.com", "googleapis.com"]

func isAllowed(_ host: String) -> Bool {
    let h = host.lowercased()
    if allowedDomains.contains(where: { h == $0 || h.hasSuffix("." + $0) }) { return true }
    // regional Google sign-in domains (google.gr, google.de, google.co.uk ...)
    return h.range(of: #"(^|\.)google\.(com?\.)?[a-z]{2,3}$"#, options: .regularExpression) != nil
}

func useModernCapture() -> Bool {
    #if compiler(>=5.8)
    if #available(macOS 13.0, *) { return true }
    #endif
    return false
}

// ================= Audio helpers (CoreAudio, classic engine) =================

func audioDeviceIDs() -> [AudioDeviceID] {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: 0)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
}

func audioDeviceName(_ id: AudioDeviceID) -> String {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: 0)
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let n = name else { return "" }
    return n.takeRetainedValue() as String
}

func findOutputDevice(containing text: String) -> AudioDeviceID? {
    return audioDeviceIDs().first { audioDeviceName($0).lowercased().contains(text.lowercased()) }
}

func defaultOutputDevice() -> AudioDeviceID? {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: 0)
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr else { return nil }
    return id
}

@discardableResult
func setDefaultOutputDevice(_ id: AudioDeviceID) -> Bool {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: 0)
    var dev = id
    return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                      UInt32(MemoryLayout<AudioDeviceID>.size), &dev) == noErr
}

// ================= Modern engine (macOS 13+, ScreenCaptureKit) =================

#if compiler(>=5.8)
@available(macOS 13.0, *)
final class ModernRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private let queue = DispatchQueue(label: "modern.recorder")
    private var sessionStarted = false
    private var stopping = false
    private var paused = false
    private var pauseStart = CMTime.invalid
    private var lastRawPTS = CMTime.invalid
    private var offset = CMTime.zero
    private var firstPTS = CMTime.invalid
    var recordedSeconds: Double = 0
    var onError: ((String) -> Void)?

    func start(displayID: CGDirectDisplayID, sourceRect: CGRect, scale: CGFloat, url: URL,
               completion: @escaping (String?) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
            guard let content = content,
                  let display = content.displays.first(where: { $0.displayID == displayID }) else {
                completion(error?.localizedDescription ?? "Could not find the display.")
                return
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let w = Int((sourceRect.width * scale).rounded()) & ~1
            let h = Int((sourceRect.height * scale).rounded()) & ~1
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = sourceRect
            cfg.width = w
            cfg.height = h
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            cfg.showsCursor = false
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.queueDepth = 6
            cfg.capturesAudio = true
            cfg.excludesCurrentProcessAudio = false
            cfg.sampleRate = 48000
            cfg.channelCount = 2
            do {
                let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
                let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
                vIn.expectsMediaDataInRealTime = true
                let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192000])
                aIn.expectsMediaDataInRealTime = true
                writer.add(vIn)
                writer.add(aIn)
                guard writer.startWriting() else {
                    completion(writer.error?.localizedDescription ?? "Could not create the video file.")
                    return
                }
                self.writer = writer
                self.videoInput = vIn
                self.audioInput = aIn
                let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.queue)
                self.stream = stream
                stream.startCapture { err in completion(err?.localizedDescription) }
            } catch {
                completion(error.localizedDescription)
            }
        }
    }

    func setPaused(_ p: Bool) {
        queue.async {
            if p && !self.paused {
                self.paused = true
                self.pauseStart = self.lastRawPTS
            } else if !p && self.paused {
                self.paused = false
            }
        }
    }

    func stop(completion: @escaping (Bool, String?) -> Void) {
        guard let stream = stream else { completion(false, "Not recording."); return }
        stream.stopCapture { _ in
            self.queue.async {
                self.stopping = true
                guard let writer = self.writer, self.sessionStarted else {
                    self.writer?.cancelWriting()
                    completion(false, "No video frames were captured.")
                    return
                }
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                writer.finishWriting {
                    completion(writer.status == .completed, writer.error?.localizedDescription)
                }
            }
        }
    }

    // SCStreamDelegate
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError?(error.localizedDescription)
    }

    // SCStreamOutput
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopping, CMSampleBufferIsValid(sampleBuffer),
              let writer = writer, writer.status == .writing else { return }
        if type == .screen {
            guard let atts = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = atts.first?[SCStreamFrameInfo.status] as? Int,
                  let status = SCFrameStatus(rawValue: raw), status == .complete else { return }
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        lastRawPTS = pts
        if paused { return }
        if pauseStart.isValid {              // first buffer after an ad: close the gap
            if sessionStarted { offset = CMTimeAdd(offset, CMTimeSubtract(pts, pauseStart)) }
            pauseStart = .invalid
        }
        if !sessionStarted {
            guard type == .screen else { return }
            writer.startSession(atSourceTime: pts)
            firstPTS = pts
            sessionStarted = true
        }
        guard let buf = retime(sampleBuffer, by: offset) else { return }
        if type == .screen {
            if let v = videoInput, v.isReadyForMoreMediaData {
                v.append(buf)
                let s = CMTimeGetSeconds(CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(buf), firstPTS))
                if s.isFinite { recordedSeconds = s }
            }
        } else if type == .audio {
            if let a = audioInput, a.isReadyForMoreMediaData { a.append(buf) }
        }
    }

    private func retime(_ sb: CMSampleBuffer, by off: CMTime) -> CMSampleBuffer? {
        if off == .zero { return sb }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        if count == 0 { return sb }
        var infos = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: count, arrayToFill: &infos, entriesNeededOut: &count)
        for i in 0..<infos.count {
            if infos[i].presentationTimeStamp.isValid {
                infos[i].presentationTimeStamp = CMTimeSubtract(infos[i].presentationTimeStamp, off)
            }
            if infos[i].decodeTimeStamp.isValid {
                infos[i].decodeTimeStamp = CMTimeSubtract(infos[i].decodeTimeStamp, off)
            }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: count,
                                              sampleTimingArray: &infos, sampleBufferOut: &out)
        return out
    }
}
#endif

// ================= JavaScript injected into the page =================

let prepareJS = #"""
(function(){
  if (!document.getElementById('rec-style')) {
    var s = document.createElement('style');
    s.id = 'rec-style';
    s.textContent = '.ytp-chrome-top,.ytp-chrome-bottom,.ytp-gradient-top,.ytp-gradient-bottom,' +
      '.ytp-pause-overlay,.ytp-ce-element,.ytp-cards-teaser,.ytp-paid-content-overlay,.iv-branding,' +
      '.ytp-spinner,.ytp-bezel,.ytp-bezel-text-wrapper,.ytp-watermark,.ytp-tooltip,' +
      '.ytp-chapter-hover-container,.ytp-autonav-endscreen-countdown-overlay{display:none!important}' +
      'html,body{overflow:hidden!important}';
    document.head.appendChild(s);
  }
  window.scrollTo(0,0);
  var p = document.getElementById('movie_player');
  var ad = !!(p && (p.classList.contains('ad-showing') || p.classList.contains('ad-interrupting')));
  var v = document.querySelector('#movie_player video.html5-main-video') || document.querySelector('video');
  if (v && !ad) { v.pause(); v.currentTime = 0; }
  return v ? (ad ? 'ok-ad' : 'ok') : 'novideo';
})()
"""#

let rectJS = #"""
(function(){
  var v = document.querySelector('#movie_player video.html5-main-video') || document.querySelector('video');
  if (!v) return '';
  var r = v.getBoundingClientRect();
  return JSON.stringify({x:r.left, y:r.top, w:r.width, h:r.height,
                         iw:window.innerWidth, ih:window.innerHeight, title:document.title});
})()
"""#

// Starts playback, watches for ads (YouTube marks the player with 'ad-showing')
// and reports the real end of the video (ignoring the end of an ad).
let playJS = #"""
(function(){
  function player(){ return document.getElementById('movie_player'); }
  function isAd(){ var p = player(); return !!(p && (p.classList.contains('ad-showing') || p.classList.contains('ad-interrupting'))); }
  function post(m){ try { window.webkit.messageHandlers.recorder.postMessage(m); } catch(e) {} }
  var v = document.querySelector('#movie_player video.html5-main-video') || document.querySelector('video');
  if (!v) return;
  if (!v.__recHooked) {
    v.__recHooked = true;
    v.addEventListener('ended', function(){
      // wait a moment: after an ad ends, YouTube loads the real video and v.ended becomes false
      setTimeout(function(){ if (!isAd() && v.ended) post('ended'); }, 1000);
    });
  }
  var p = player();
  if (p && !window.__recObs) {
    var last = isAd();
    window.__recObs = new MutationObserver(function(){
      var a = isAd();
      if (a !== last) { last = a; post(a ? 'ad-start' : 'ad-end'); }
    });
    window.__recObs.observe(p, {attributes: true, attributeFilter: ['class']});
  }
  post(isAd() ? 'ad-start' : 'ad-end');
  v.play();
})()
"""#

let cleanupJS = #"""
(function(){
  var s = document.getElementById('rec-style'); if (s) s.remove();
  if (window.__recObs) { window.__recObs.disconnect(); window.__recObs = null; }
})()
"""#

let screenSettingsPath = "macOS 13 or later: System Settings → Privacy & Security → Screen Recording\nmacOS 12 Monterey: System Preferences → Security & Privacy → Privacy → Screen Recording"
let micSettingsPath = "System Preferences → Security & Privacy → Privacy → Microphone"

// ================= App =================

class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate,
                   WKScriptMessageHandler, AVCaptureFileOutputRecordingDelegate {
    var window: NSWindow!
    var webView: WKWebView!
    var recordButton: NSButton!

    // recording state
    var session: AVCaptureSession?              // classic engine
    var movieOutput: AVCaptureMovieFileOutput?  // classic engine
    var modernRecorder: AnyObject?              // modern engine (ModernRecorder)
    var currentURL: URL?
    var isRecording = false
    var isBusy = false
    var recordingPaused = false   // true while an ad is playing
    var adAtStart = false
    var previousOutput: AudioDeviceID?
    var recordTimer: Timer?
    let captureQueue = DispatchQueue(label: "capture.queue")

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()          // keeps you signed in
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(self, name: "recorder")
        if #available(macOS 12.3, *) {
            config.preferences.isElementFullscreenEnabled = true
        } else {
            config.preferences.setValue(true, forKey: "fullScreenEnabled")
        }

        webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = safariUA
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = self
        webView.uiDelegate = self

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = appName
        window.contentView = webView
        window.center()
        window.setFrameAutosaveName("MainWindow")
        window.collectionBehavior = [.fullScreenPrimary]

        // Record button in the top-right corner of the window
        let acc = NSTitlebarAccessoryViewController()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 210, height: 30))
        recordButton = NSButton(title: "", target: self, action: #selector(toggleRecording))
        recordButton.bezelStyle = .rounded
        recordButton.frame = NSRect(x: 4, y: 1, width: 200, height: 28)
        container.addSubview(recordButton)
        acc.view = container
        acc.layoutAttribute = .right
        window.addTitlebarAccessoryViewController(acc)
        setButton("●  Record", color: .systemRed)

        window.makeKeyAndOrderFront(nil)
        webView.load(URLRequest(url: homeURL))
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        if isRecording { movieOutput?.stopRecording() }
        if let prev = previousOutput { setDefaultOutputDevice(prev) }
    }

    func setButton(_ title: String, color: NSColor) {
        let attr = NSMutableAttributedString(string: title)
        attr.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: 1))
        attr.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                          range: NSRange(location: 0, length: attr.length))
        recordButton.attributedTitle = attr
    }

    func showAlert(_ title: String, _ text: String, extraButton: String? = nil, extraAction: (() -> Void)? = nil) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        if let b = extraButton { a.addButton(withTitle: b) }
        if a.runModal() == .alertSecondButtonReturn { extraAction?() }
    }

    func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    // ================= Recording: start =================

    @objc func toggleRecording() {
        if isBusy { return }
        if isRecording { stopRecording() } else { startRecordingFlow() }
    }

    func startRecordingFlow() {
        // 1. Screen Recording permission (both engines)
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            showAlert("Screen Recording permission needed",
                      "Tick \"\(appName)\" here:\n\n\(screenSettingsPath)\n\nThen quit the app (Cmd+Q) and open it again.",
                      extraButton: "Open Settings",
                      extraAction: { self.openPrivacyPane("Privacy_ScreenCapture") })
            return
        }
        // 2. Modern engine (macOS 13+): sound is captured directly, nothing else needed
        if useModernCapture() {
            prepareAndStart(blackhole: nil, multiOutput: nil)
            return
        }
        // 3. Classic engine (Monterey): Microphone permission, to read the sound from BlackHole
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            prepareClassic()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    if granted { self.prepareClassic() } else { self.micDeniedAlert() }
                }
            }
        default:
            micDeniedAlert()
        }
    }

    func micDeniedAlert() {
        showAlert("Microphone permission needed",
                  "On macOS 12 Monterey, \(appName) records the video's sound through BlackHole, which macOS treats as a microphone. Your real microphone is never used.\n\nTick \"\(appName)\" here:\n\(micSettingsPath)",
                  extraButton: "Open Settings",
                  extraAction: { self.openPrivacyPane("Privacy_Microphone") })
    }

    func prepareClassic() {
        let audioDevices = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInMicrophone, .externalUnknown],
                                                            mediaType: .audio, position: .unspecified).devices
        guard let blackhole = audioDevices.first(where: { $0.localizedName.lowercased().contains("blackhole") }) else {
            showAlert("BlackHole not found",
                      "On macOS 12 Monterey, recording needs the free BlackHole 2ch audio driver (existential.audio/blackhole). See the README for setup instructions.")
            return
        }
        guard let multi = findOutputDevice(containing: "multi-output") else {
            showAlert("Multi-Output Device not found",
                      "Open Audio MIDI Setup and create a \"Multi-Output Device\" that includes your speakers and BlackHole 2ch. See the README for step-by-step instructions.")
            return
        }
        prepareAndStart(blackhole: blackhole, multiOutput: multi)
    }

    func prepareAndStart(blackhole: AVCaptureDevice?, multiOutput: AudioDeviceID?) {
        isBusy = true
        recordButton.isEnabled = false
        webView.evaluateJavaScript(prepareJS) { result, _ in
            let r = result as? String
            self.adAtStart = (r == "ok-ad")
            if r != "ok" && r != "ok-ad" {
                self.isBusy = false
                self.recordButton.isEnabled = true
                self.webView.evaluateJavaScript(cleanupJS, completionHandler: nil)
                self.showAlert("No video found", "Open a video first, then click Record.")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                self.webView.evaluateJavaScript(rectJS) { res, _ in
                    self.beginCapture(jsResult: res, blackhole: blackhole, multiOutput: multiOutput)
                }
            }
        }
    }

    func failBeforeStart(_ title: String, _ text: String) {
        restoreAfterRecording()
        showAlert(title, text)
    }

    func beginCapture(jsResult: Any?, blackhole: AVCaptureDevice?, multiOutput: AudioDeviceID?) {
        guard let s = jsResult as? String, let data = s.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            failBeforeStart("No video found", "Open a video first, then click Record.")
            return
        }
        func num(_ k: String) -> CGFloat { CGFloat((obj[k] as? NSNumber)?.doubleValue ?? 0) }
        let x = num("x"), y = num("y"), w = num("w"), h = num("h"), iw = num("iw"), ih = num("ih")
        let left = max(0, x), top = max(0, y)
        let right = min(iw, x + w), bottom = min(ih, y + h)
        guard iw > 0, right - left > 50, bottom - top > 50 else {
            failBeforeStart("Video not visible", "Make sure the video is visible in the window and try again.")
            return
        }

        // Page coordinates -> screen coordinates
        let scale = webView.bounds.width / iw
        var r = NSRect(x: left * scale, y: top * scale, width: (right - left) * scale, height: (bottom - top) * scale)
        if !webView.isFlipped { r.origin.y = webView.bounds.height - r.maxY }
        let inWindow = webView.convert(r, to: nil)
        let onScreen = window.convertToScreen(inWindow)
        guard let screen = window.screen ?? NSScreen.main,
              let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            failBeforeStart("Display error", "Could not find the window's display.")
            return
        }
        let displayID = CGDirectDisplayID(num.uint32Value)

        // File name on the Desktop
        var title = (obj["title"] as? String) ?? "Video"
        if title.hasSuffix(" - YouTube") { title = String(title.dropLast(10)) }
        if let range = title.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) { title.removeSubrange(range) }
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|")
        title = title.components(separatedBy: bad).joined(separator: "-")
        if title.count > 80 { title = String(title.prefix(80)) }
        if title.trimmingCharacters(in: .whitespaces).isEmpty { title = "Video" }
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let url = desktop.appendingPathComponent("\(title) \(df.string(from: Date())).mov")
        currentURL = url

        // Lock the window while recording
        window.level = .floating
        window.isMovable = false
        window.styleMask.remove(.resizable)

        if useModernCapture() {
            startModern(displayID: displayID, screen: screen, onScreen: onScreen, url: url)
        } else if let bh = blackhole, let multi = multiOutput {
            startClassic(displayID: displayID, screen: screen, onScreen: onScreen, url: url,
                         blackhole: bh, multiOutput: multi)
        } else {
            failBeforeStart("Recording error", "Audio setup is missing.")
        }
    }

    // ----- Modern engine (macOS 13+) -----
    func startModern(displayID: CGDirectDisplayID, screen: NSScreen, onScreen: NSRect, url: URL) {
        #if compiler(>=5.8)
        if #available(macOS 13.0, *) {
            // ScreenCaptureKit uses display coordinates with the origin at the top-left
            let src = CGRect(x: (onScreen.minX - screen.frame.minX).rounded(),
                             y: (screen.frame.maxY - onScreen.maxY).rounded(),
                             width: onScreen.width.rounded(.down),
                             height: onScreen.height.rounded(.down))
            let rec = ModernRecorder()
            rec.onError = { [weak self] _ in
                DispatchQueue.main.async { if self?.isRecording == true { self?.stopRecording() } }
            }
            modernRecorder = rec
            rec.start(displayID: displayID, sourceRect: src, scale: screen.backingScaleFactor, url: url) { err in
                DispatchQueue.main.async {
                    if let err = err {
                        self.modernRecorder = nil
                        self.failBeforeStart("Recording error", err)
                    } else {
                        self.recordingDidStart()
                    }
                }
            }
            return
        }
        #endif
        failBeforeStart("Recording error", "This recording engine is not available on this Mac.")
    }

    // ----- Classic engine (macOS 12 Monterey, tested) -----
    func startClassic(displayID: CGDirectDisplayID, screen: NSScreen, onScreen: NSRect, url: URL,
                      blackhole: AVCaptureDevice, multiOutput: AudioDeviceID) {
        #if !compiler(>=6.0)
        var crop = NSRect(x: (onScreen.minX - screen.frame.minX).rounded(.up),
                          y: (onScreen.minY - screen.frame.minY).rounded(.up),
                          width: onScreen.width.rounded(.down),
                          height: onScreen.height.rounded(.down))
        crop.size.width -= crop.size.width.truncatingRemainder(dividingBy: 2)
        crop.size.height -= crop.size.height.truncatingRemainder(dividingBy: 2)

        let session = AVCaptureSession()
        guard let screenInput = AVCaptureScreenInput(displayID: displayID) else {
            failBeforeStart("Recording error", "Could not capture the screen.")
            return
        }
        screenInput.cropRect = crop
        screenInput.minFrameDuration = CMTime(value: 1, timescale: 30)
        screenInput.capturesCursor = false
        screenInput.capturesMouseClicks = false
        guard session.canAddInput(screenInput) else {
            failBeforeStart("Recording error", "Could not capture the screen.")
            return
        }
        session.addInput(screenInput)

        guard let audioInput = try? AVCaptureDeviceInput(device: blackhole), session.canAddInput(audioInput) else {
            failBeforeStart("Audio error", "Could not read audio from BlackHole.")
            return
        }
        session.addInput(audioInput)

        let output = AVCaptureMovieFileOutput()
        guard session.canAddOutput(output) else {
            failBeforeStart("Recording error", "Could not create the video file.")
            return
        }
        session.addOutput(output)
        if let vc = output.connection(with: .video) {
            output.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.h264], for: vc)
        }

        // System audio -> Multi-Output Device (so it also reaches BlackHole)
        previousOutput = defaultOutputDevice()
        setDefaultOutputDevice(multiOutput)

        self.session = session
        self.movieOutput = output
        captureQueue.async {
            session.startRunning()
            output.startRecording(to: url, recordingDelegate: self)
        }
        #else
        failBeforeStart("Recording not supported",
                        "The classic recording engine is not available with this version of Apple's developer tools.")
        #endif
    }

    // ================= Recording: running / stop =================

    func recordingDidStart() {
        isRecording = true
        isBusy = false
        recordButton.isEnabled = true
        if adAtStart { setAdState(true) }
        updateRecordLabel()
        recordTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.updateRecordLabel()
        }
        webView.evaluateJavaScript(playJS, completionHandler: nil)
    }

    func stopRecording() {
        guard isRecording else { return }
        isBusy = true
        recordButton.isEnabled = false
        #if compiler(>=5.8)
        if #available(macOS 13.0, *), let rec = modernRecorder as? ModernRecorder {
            rec.stop { ok, err in
                DispatchQueue.main.async {
                    self.modernRecorder = nil
                    self.recordingDidFinish(ok: ok, url: self.currentURL, errorText: err)
                }
            }
            return
        }
        #endif
        if let output = movieOutput { captureQueue.async { output.stopRecording() } }
    }

    func recordingDidFinish(ok: Bool, url: URL?, errorText: String?) {
        restoreAfterRecording()
        if ok, let url = url {
            showAlert("Recording saved",
                      "\"\(url.lastPathComponent)\" was saved to your Desktop.",
                      extraButton: "Show in Finder",
                      extraAction: { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        } else {
            showAlert("Recording failed", errorText ?? "Unknown error.")
        }
    }

    func restoreAfterRecording() {
        recordTimer?.invalidate(); recordTimer = nil
        if let prev = previousOutput { setDefaultOutputDevice(prev) }
        previousOutput = nil
        window.level = .normal
        window.isMovable = true
        window.styleMask.insert(.resizable)
        webView.evaluateJavaScript(cleanupJS, completionHandler: nil)
        isRecording = false
        isBusy = false
        recordingPaused = false
        adAtStart = false
        recordButton.isEnabled = true
        setButton("●  Record", color: .systemRed)
    }

    func recordedSecondsNow() -> Int {
        #if compiler(>=5.8)
        if #available(macOS 13.0, *), let rec = modernRecorder as? ModernRecorder {
            let s = rec.recordedSeconds
            return s.isFinite && s > 0 ? Int(s) : 0
        }
        #endif
        if let out = movieOutput {
            let s = CMTimeGetSeconds(out.recordedDuration)
            if s.isFinite && s > 0 { return Int(s) }
        }
        return 0
    }

    func updateRecordLabel() {
        let secs = recordedSecondsNow()
        let time = String(format: "%02d:%02d", secs / 60, secs % 60)
        if recordingPaused {
            setButton("‖  Ad – paused  \(time)", color: .systemOrange)
        } else {
            setButton("■  Stop  \(time)", color: .systemRed)
        }
    }

    // Pause the file while an ad plays, resume when the real video is back
    func setAdState(_ ad: Bool) {
        guard isRecording else { return }
        if ad && !recordingPaused {
            recordingPaused = true
            pauseEngine(true)
        } else if !ad && recordingPaused {
            recordingPaused = false
            pauseEngine(false)
        }
        updateRecordLabel()
    }

    func pauseEngine(_ p: Bool) {
        #if compiler(>=5.8)
        if #available(macOS 13.0, *), let rec = modernRecorder as? ModernRecorder {
            rec.setPaused(p)
            return
        }
        #endif
        if let out = movieOutput {
            captureQueue.async { if p { out.pauseRecording() } else { out.resumeRecording() } }
        }
    }

    // --- AVCaptureFileOutputRecordingDelegate (classic engine) ---
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async { self.recordingDidStart() }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        session?.stopRunning()
        var ok = (error == nil)
        if let e = error as NSError?,
           let finished = e.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool, finished {
            ok = true
        }
        DispatchQueue.main.async {
            self.session = nil
            self.movieOutput = nil
            self.recordingDidFinish(ok: ok, url: outputFileURL, errorText: error?.localizedDescription)
        }
    }

    // --- Messages from the page ---
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "recorder", isRecording, let body = message.body as? String else { return }
        switch body {
        case "ended":    stopRecording()
        case "ad-start": setAdState(true)
        case "ad-end":   setAdState(false)
        default: break
        }
    }

    // ================= Navigation =================

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host else { decisionHandler(.allow); return }
        let isMainFrame = action.targetFrame?.isMainFrame ?? true
        if !isMainFrame || isAllowed(host) {
            decisionHandler(.allow)
        } else {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if let host = url.host, isAllowed(host) {
                webView.load(URLRequest(url: url))
            } else {
                NSWorkspace.shared.open(url)
            }
        }
        return nil
    }

    // ================= Menus =================

    @objc func goBack() { webView.goBack() }
    @objc func goForward() { webView.goForward() }
    @objc func reloadPage() { webView.reload() }
    @objc func goHome() { webView.load(URLRequest(url: homeURL)) }
    @objc func zoomIn() { webView.pageZoom = min(webView.pageZoom + 0.1, 3.0) }
    @objc func zoomOut() { webView.pageZoom = max(webView.pageZoom - 0.1, 0.5) }
    @objc func zoomReset() { webView.pageZoom = 1.0 }

    func item(_ title: String, _ action: Selector, _ key: String,
              _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = target
        return i
    }

    func buildMenu() {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(item("About \(appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Hide \(appName)", #selector(NSApplication.hide(_:)), "h"))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Quit \(appName)", #selector(NSApplication.terminate(_:)), "q"))
        let appItem = NSMenuItem(); appItem.submenu = appMenu; main.addItem(appItem)

        let edit = NSMenu(title: "Edit")
        edit.addItem(item("Undo", Selector(("undo:")), "z"))
        edit.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        let editItem = NSMenuItem(); editItem.submenu = edit; main.addItem(editItem)

        let view = NSMenu(title: "View")
        view.addItem(item("Back", #selector(goBack), "[", target: self))
        view.addItem(item("Forward", #selector(goForward), "]", target: self))
        view.addItem(item("Reload", #selector(reloadPage), "r", target: self))
        view.addItem(item("Home", #selector(goHome), "h", [.command, .shift], target: self))
        view.addItem(.separator())
        view.addItem(item("Zoom In", #selector(zoomIn), "+", target: self))
        view.addItem(item("Zoom Out", #selector(zoomOut), "-", target: self))
        view.addItem(item("Actual Size", #selector(zoomReset), "0", target: self))
        view.addItem(.separator())
        view.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        let viewItem = NSMenuItem(); viewItem.submenu = view; main.addItem(viewItem)

        let rec = NSMenu(title: "Record")
        rec.addItem(item("Start / Stop Recording", #selector(toggleRecording), "r", [.command, .shift], target: self))
        let recItem = NSMenuItem(); recItem.submenu = rec; main.addItem(recItem)

        let win = NSMenu(title: "Window")
        win.addItem(item("Minimize", #selector(NSWindow.miniaturize(_:)), "m"))
        win.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        let winItem = NSMenuItem(); winItem.submenu = win; main.addItem(winItem)

        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
SWIFT

# ---------- 2. App icon (original design: play button) ----------
cat > "$WORK/icon.swift" <<'SWIFT'
import Cocoa
let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let bg = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(calibratedRed: 0.20, green: 0.22, blue: 0.32, alpha: 1),
           ending: NSColor(calibratedRed: 0.06, green: 0.06, blue: 0.12, alpha: 1))!.draw(in: bg, angle: -90)
NSColor(calibratedRed: 1.0, green: 0.55, blue: 0.20, alpha: 1).setFill()
NSBezierPath(ovalIn: NSRect(x: 272, y: 272, width: 480, height: 480)).fill()
let tri = NSBezierPath()
tri.move(to: NSPoint(x: 445, y: 385)); tri.line(to: NSPoint(x: 445, y: 639)); tri.line(to: NSPoint(x: 655, y: 512)); tri.close()
NSColor.white.setFill(); tri.fill()
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
SWIFT

echo "Building the app (this can take 1-2 minutes the first time)..."
swiftc -O "$WORK/main.swift" -o "$APP/Contents/MacOS/$EXEC_NAME" \
  -framework Cocoa -framework WebKit -framework AVFoundation -framework CoreAudio -framework CoreMedia

if swiftc "$WORK/icon.swift" -o "$WORK/makeicon" -framework Cocoa 2>/dev/null && "$WORK/makeicon" "$WORK/icon1024.png"; then
  ICONSET="$WORK/AppIcon.iconset"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$WORK/icon1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s*2))
    sips -z $d $d "$WORK/icon1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" || true
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>local.tubelover</string>
    <key>CFBundleExecutable</key><string>$EXEC_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>11.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 TubeLover contributors. MIT License. Built for macOS 12 Monterey. Not affiliated with YouTube or Google.</string>
    <key>NSMicrophoneUsageDescription</key><string>Used only on macOS 12 Monterey, to record the video's sound through the BlackHole audio driver.</string>
    <key>NSDesktopFolderUsageDescription</key><string>Recordings are saved to your Desktop.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || true

DEST="/Applications"
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
pkill -x "$EXEC_NAME" 2>/dev/null || true
sleep 1
rm -rf "$DEST/$APP_NAME.app"
mv "$APP" "$DEST/"
rm -rf "$WORK"
touch "$DEST/$APP_NAME.app"

open "$DEST/$APP_NAME.app"
echo ""
echo "Done! $APP_NAME is installed at: $DEST/$APP_NAME.app"
echo "Tip: right-click its Dock icon → Options → Keep in Dock."
