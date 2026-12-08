import SwiftUI
import SnapCore

#if DEBUG
/// Captured on first reference — as close to app launch as this debug
/// instrumentation can get, since `AppModel()` (via `ContentView`'s
/// `@State`) is among the very first things SwiftUI evaluates.
/// `nonisolated`: read from `SnapSession`/`PreviewView`, which aren't on
/// the main actor — this project's default actor isolation would
/// otherwise make a bare top-level `let`/`func` main-actor-isolated too.
nonisolated let appLaunchTime = Date()
nonisolated func msSinceLaunch() -> Int { Int(Date().timeIntervalSince(appLaunchTime) * 1000) }
#endif

@Observable @MainActor
final class AppModel {
    enum Phase: Equatable { case live, naming, review, sending, sent, failed }

    let language = Language.from(systemCode: Locale.preferredLanguages.first ?? "en")
    private(set) var phase: Phase = .live
    var tokenPrompt = false                 // the server's GitHub token was refused: ask whether to open its page
    private(set) var full: Data?            // the capture, uncropped, with its EXIF
    private(set) var preview: UIImage?      // decoded once, shown until retake or the post eject
    private(set) var ejecting = false       // the print sliding out of the viewfinder after post fires
    private(set) var fix: (Double, Double)?
    private(set) var names: [String] = []
    private(set) var nameIndex = 0
    private(set) var showIndex = false      // "[n]" and the inverted row, from the first turn on
    private(set) var place: String?
    private(set) var date: String?
    private(set) var sign: String?          // "Post sent." / "SENDING ERROR"
    private(set) var naming = false         // true from fetchNames() start until this fetch lands
    private(set) var isLive = false          // the session has started running
    private(set) var picked = false          // the photo up came from the library, not the shutter — the print wears the Upload badge
    let camera = SnapSession()
    private let location = LocationSource()
    private let voiceTrigger = VoiceTrigger()
    private var configured = false
    private var capturing = false
    private var namingTask: Task<Void, Never>?
    private var placeTask: Task<Void, Never>?
    private var fetchID = 0
    private var saved = false               // already in the library — a retry must not add it twice
    private var pickedAssetID: String?      // the library asset behind an Upload-button photo — favourited once it is sent
    private var failedSend: (file: String, name: String)?   // the name on the LCD when a send failed — offered once if the same photo comes up again
    private var carriedName: String?                          // taken from `failedSend` for this photo; laid over its first suggestions
    private var placeDone = false           // the place lookup for this shot has finished (or there is none)
    private var previewTask: Task<Void, Never>?   // decodes `preview`; cancelled on retake/post-success
#if DEBUG
    private var loggedFirstNamesRequest = false
#endif

    var shutterHeld = false                 // finger on the button: the voice trigger stays quiet
    var shutterLocked: Bool { capturing || (phase != .live && phase != .sent) }
    var controlsEnabled: Bool { phase == .naming || phase == .review || phase == .failed }
    var name: String {
        if !names.isEmpty { return names[nameIndex] }
        if phase == .naming && naming { return "…" }
        return Strings.t(.empty, language)
    }
    var nameRow: String { showIndex && !names.isEmpty ? "[\(nameIndex + 1)] \(name)" : name }

#if DEBUG
    init() { print("t+\(msSinceLaunch()) ms: AppModel.init end") }
#endif

    func start() {
        #if DEBUG
        print("t+\(msSinceLaunch()) ms: start() entry")
        #endif
        // The wheel's first tick must not load eight WAVs mid-drag.
        DispatchQueue.global(qos: .utility).async { Sounds.preload() }
        guard !configured else { camera.start(); location.start(); return }
        // The voice trigger holds its tongue while a finger is on the
        // shutter — the button owns the shot then.
        voiceTrigger.onTrigger = { [weak self] in
            guard let self, !self.shutterHeld else { return }
            self.shoot()
        }
        camera.onDidStartRunning = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isLive = true
                #if DEBUG
                print("t+\(msSinceLaunch()) ms: isLive (didStartRunning)")
                #endif
                // Everything that isn't the camera itself waits until the
                // camera is confirmed live, so cold start is never blocked
                // by Keychain I/O, CoreLocation, or a speech/microphone
                // permission prompt.
                Secret.seedIfNeeded()
                self.location.start()
                if self.phase == .live { self.voiceTrigger.start() }
            }
        }
        // Off the main thread: configure() and startRunning() are both
        // blocking AVFoundation calls. Kick this off first, then the rest.
        // `configured` only becomes true once that has actually succeeded.
        #if DEBUG
        print("t+\(msSinceLaunch()) ms: configureAndStart called")
        #endif
        camera.configureAndStart { [weak self] error in
            guard let self else { return }
            Task { @MainActor in if error == nil { self.configured = true } }
        }
    }
    func stop() { camera.stop(); location.stop(); voiceTrigger.stop() }

    func shoot() {
        guard !shutterLocked else { return }
        sign = nil
        capturing = true
        voiceTrigger.stop(keepSession: true)
        camera.freezePreview(true)                 // instant still, until retake or a finished post
        Sounds.play("shutter")   // the decided voice: the short ti-k (tchack stays shelved in Sounds/)
        let fix = location.usableFix
        camera.capture { [weak self] result in
            guard let self else { return }
            capturing = false
            guard let data = try? result.get() else { camera.freezePreview(false); return }
            begin(with: data, fix: fix)
        }
    }

    /// The Upload button: only while the print is empty, like the shutter.
    var canPick: Bool { !shutterLocked && full == nil }

    /// A photo picked from the library takes the capture's place: the
    /// same naming, place and date, the same post — its date and place
    /// come from its own EXIF. It is already in the library, so post
    /// only uploads it — and, when the picker gave its identifier, marks
    /// that asset as a favourite once it is sent ("Share with Snap" hands
    /// over the file only, so there it stays as it is).
    func usePicked(_ data: Data, assetID: String? = nil) {
        guard canPick else { return }
        sign = nil
        voiceTrigger.stop(keepSession: true)
        camera.freezePreview(true)
        begin(with: data, fix: GPSDictionary.coordinate(in: data))
        picked = true
        saved = true
        pickedAssetID = assetID
    }

    /// "Share with Snap": the extension left the photo on the handoff
    /// pasteboard. Taken (and the pasteboard emptied) only while the print
    /// is empty; otherwise it waits for the next time Snap comes forward.
    func takeShared() {
        guard canPick,
              let board = UIPasteboard(name: UIPasteboard.Name(Handoff.pasteboard), create: true),   // made by the extension; `false` may not find it from here
              let data = board.data(forPasteboardType: Handoff.pasteboardType) else { return }
        board.items = []
        usePicked(data)
    }

    /// A photo is up: date, place lookup, names and the decoded print —
    /// shared by the shutter and the Upload button.
    private func begin(with data: Data, fix: (Double, Double)?) {
        full = data
        carriedName = nil
        if let failed = failedSend, failed.file == (try? Filename.from(jpeg: data)) { carriedName = failed.name }
        failedSend = nil   // once: whatever happens next, it is not offered again
        self.fix = fix
        date = TakenDate.from(jpeg: data)
        place = nil
        names = []; nameIndex = 0; showIndex = false
        saved = false
        picked = false
        pickedAssetID = nil
        phase = .naming
        placeTask?.cancel()
        if let fix {
            placeDone = false
            placeTask = Task { [weak self] in
                guard let self else { return }
                let name = await self.location.placeName(for: fix)
                guard !Task.isCancelled else { return }
                self.place = name
                self.placeDone = true
            }
        } else {
            placeTask = nil
            placeDone = true
        }
        fetchNames()
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) { UIImage(data: data) }.value
            guard !Task.isCancelled else { return }
            self?.preview = image
        }
    }

    /// Six names from Claude; the shutter breathes meanwhile. A later call
    /// (the wheel's centre button) supersedes an in-flight one — the stale
    /// fetch's answer, whenever it lands, is discarded.
    func fetchNames() {
        guard let full else { return }
        namingTask?.cancel()
        fetchID += 1
        let myID = fetchID
        naming = true
        #if DEBUG
        if !loggedFirstNamesRequest {
            loggedFirstNamesRequest = true
            print("t+\(msSinceLaunch()) ms: first names request sent")
        }
        #endif
        namingTask = Task {
            let got = await Namer.suggest(for: full, language: .en)   // the site captions in English, whatever the UI language
            guard myID == fetchID, !Task.isCancelled else { return }   // superseded or cancelled: do nothing
            (names, nameIndex) = NameCarryOver.apply(carriedName, to: got)
            carriedName = nil   // only the first answer for this photo; the wheel's centre button gets fresh ones
            showIndex = true   // "[1] <name>" inverted at once, not just after the first manual step
            namingTask = nil
            naming = false
            if phase == .naming { phase = .review }
        }
    }

    /// Clamped, not wrapped: at either end, further steps do nothing.
    /// Returns whether the index actually moved, so a caller (the wheel)
    /// knows whether this step earned a haptic tick.
    @discardableResult
    func step(_ delta: Int) -> Bool {
        guard !names.isEmpty else { return false }
        let clamped = min(max(nameIndex + delta, 0), names.count - 1)
        guard clamped != nameIndex else { return false }
        nameIndex = clamped
        showIndex = true
        return true
    }

    /// The drum's own selection — sets the index directly (clamped) rather
    /// than by a relative delta.
    func select(_ i: Int) {
        guard !names.isEmpty else { return }
        let clamped = min(max(i, 0), names.count - 1)
        guard clamped != nameIndex else { return }
        nameIndex = clamped
        showIndex = true
    }

    func retake() {
        // Sounds.play("crunch")   // retired — the rewind zip on the slider is the discard sound now
        namingTask?.cancel(); namingTask = nil; naming = false
        fetchID += 1   // a late (cooperatively-cancelled but not-yet-resumed) fetch must not land after this
        placeTask?.cancel(); placeTask = nil
        previewTask?.cancel(); previewTask = nil
        camera.freezePreview(false)
        full = nil; preview = nil; names = []; sign = nil; phase = .live
        place = nil; date = nil; nameIndex = 0; showIndex = false
        saved = false; picked = false
        voiceTrigger.start()
    }

    /// The whole post experience with nothing sent — the eject sound,
    /// the print sliding out, the sending pause, the landing, the
    /// "hangs on the site" sign — while the photo goes neither to the
    /// library nor to the site. Lives on the Snap logo: the demo.
    func demoPost() {
        guard full != nil, controlsEnabled else { return }
        namingTask?.cancel(); namingTask = nil; naming = false
        phase = .sending
        Sounds.play("eject") { self.eject() }   // the slider would have played this on the real post
        Task {
            try? await Task.sleep(for: .milliseconds(1200))   // the pretend upload
            phase = .sent
            sign = Strings.t(.postSent, language)
            // Sounds.play("thup")   // retired 2026-09-22 — the post ends on the sheet sound
            voiceTrigger.start()
            camera.freezePreview(false)
            full = nil; preview = nil; names = []
            place = nil; date = nil; nameIndex = 0; showIndex = false
            saved = false; picked = false
            try? await Task.sleep(for: .seconds(9))
            if phase == .sent { sign = nil; phase = .live }
        }
    }

    /// How long the print takes to slide out — ContentView animates by it.
    static let ejectDuration = 0.71

    /// The eject sound runs on this long after the sheet is gone.
    static let ejectSoundTail = 0.19

    /// The print slides out to the right, the square back to the live
    /// camera; the eject sound runs the whole slide and a short tail past it.
    private func eject() {
        ejecting = true
        Task {
            try? await Task.sleep(for: .seconds(Self.ejectDuration + Self.ejectSoundTail))
            Sounds.stop("eject")
        }
        Task {
            try? await Task.sleep(for: .seconds(Self.ejectDuration + 0.05))
            camera.freezePreview(false)
            previewTask?.cancel(); previewTask = nil
            preview = nil
            ejecting = false
        }
    }

    /// A fresh encode with the LCD's current name and place; to the
    /// library once, then to the site every time (a retry after `.failed`
    /// re-encodes with whatever the LCD shows now — the site always gets
    /// the current name; the library copy, saved only on the first
    /// attempt, keeps whichever name was current then).
    func post() {
        guard let full, controlsEnabled else { return }
        namingTask?.cancel(); namingTask = nil; naming = false
        phase = .sending
        // The print leaves with the eject sound: once it is audible, it
        // slides out of the viewfinder and the square goes back to the
        // live camera while the upload runs on. `full` stays for the
        // upload (and a retry).
        Sounds.play("eject") { self.eject() }
        Task {
            // Bounded poll, not a race: the bridged CLGeocoder call can't
            // actually be cancelled, so this only bounds our own wait —
            // whatever `place` holds once `placeDone` (or the 3 s cap) is
            // what ships.
            var waited = 0
            while !placeDone && waited < 30 {
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            do {
                var extra: [CFString: Any] = [:]
                Metadata.stamp(&extra, name: names.isEmpty ? nil : names[nameIndex], place: place)
                let gps = fix.map { GPSDictionary.make(latitude: $0.0, longitude: $0.1) }
                let square = try await Task.detached(priority: .userInitiated) {
                    try SquareCrop.centered(in: full, gps: gps, extra: extra)
                }.value
                if !saved {
                    try await PhotoSaver.saveAsFavorite(square)
                    saved = true
                }
                try await Uploader.send(square)
                if let id = pickedAssetID { await PhotoSaver.favorite(assetID: id); pickedAssetID = nil }
                phase = .sent
                sign = Strings.t(.postSent, language)
                // Sounds.play("thup")   // retired 2026-09-22 — the post ends on the sheet sound
                voiceTrigger.start()   // the shutter itself unlocks at .sent too — listen again from here
                camera.freezePreview(false)
                previewTask?.cancel(); previewTask = nil
                self.full = nil; self.preview = nil; names = []
                place = nil; date = nil; nameIndex = 0; showIndex = false
                saved = false; picked = false
                try? await Task.sleep(for: .seconds(9))
                if phase == .sent { sign = nil; phase = .live }
            } catch {
                Sounds.play("knock")   // the door didn't open
                if !names.isEmpty, let file = try? Filename.from(jpeg: full) { failedSend = (file, names[nameIndex]) }
                phase = .failed
                let kind = failureKind(error)
                sign = SendFailure.sign(kind, language)
                tokenPrompt = SendFailure.isGitHubTokenRefused(kind)   // asks once; the LCD keeps the code
                #if DEBUG
                print("send failed: \(error)")
                #endif
            }
        }
    }

    /// What went wrong, for the LCD's sign (a number and a short word) and for the token prompt.
    private func failureKind(_ error: Error) -> SendFailure.Kind {
        let kind: SendFailure.Kind
        switch error {
        case UploadError.refused(let status, let text): kind = .http(status: status, text: text)
        case UploadError.noSecret:                      kind = .noSecret
        case let e as URLError:                         kind = .transport(code: e.code.rawValue)
        case is SaveError:                              kind = .saveFailed
        case is SnapError:                              kind = .badImage
        default:                                        kind = .other
        }
        return kind
    }
}
