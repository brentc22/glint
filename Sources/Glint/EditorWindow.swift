import AppKit
import GlintCore
import SwiftUI

/// The annotation window. Closing it keeps your edits — the file and clipboard get the
/// annotated version — because losing work to a stray ⌘W is worse than an extra undo.
@MainActor
final class EditorWindow: NSWindow, NSWindowDelegate {
    private static var open: [EditorWindow] = []
    private let model: EditorModel
    private let onPin: (Capture) -> Void

    static func show(_ capture: Capture, onPin: @escaping (Capture) -> Void) {
        let window = EditorWindow(capture: capture, onPin: onPin)
        open.append(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private init(capture: Capture, onPin: @escaping (Capture) -> Void) {
        model = EditorModel(capture: capture)
        self.onPin = onPin
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: min(max(capture.pointSize.width + 120, 1000), screen.width * 0.9),
                          height: min(max(capture.pointSize.height + 160, 560), screen.height * 0.9))
        super.init(contentRect: CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                                       width: size.width, height: size.height),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "Glint"
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        minSize = CGSize(width: 960, height: 460)
        delegate = self

        let canvas = CanvasView(model: model)
        canvas.commands = .init(copy: { [weak self] in self?.copyImage() },
                                save: { [weak self] in self?.save() },
                                close: { [weak self] in self?.finish() },
                                done: { [weak self] in self?.finish() })
        let toolbar = NSHostingView(rootView: EditorToolbar(model: model, actions: .init(
            copy: { [weak self] in self?.copyImage() },
            save: { [weak self] in self?.save() },
            pin: { [weak self] in self?.pin() },
            copyText: { [weak self] in self?.copyText() },
            redact: { [weak self] in self?.redact() },
            upload: { [weak self] in self?.upload() },
            done: { [weak self] in self?.finish() })))

        let root = NSView()
        [toolbar, canvas].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; root.addSubview($0) }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 76),  // clear of the traffic lights
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 52),
            canvas.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        contentView = root
        makeFirstResponder(canvas)
    }

    /// What the capture has now, so the same edits aren't written and copied twice.
    private var applied = Document.State()
    /// A failed `apply` keeps the window open once, not forever.
    private var warnedOnClose = false

    /// False when the edits didn't make it into the capture or its file. The caller then stops:
    /// copying or uploading now could hand out the version without the redactions.
    private func apply(quitting: Bool = false) -> Bool {
        let state = model.document.state
        guard state != applied else { return true }
        do {
            try model.capture.update(model.export(), quitting: quitting)
            applied = state
            return true
        } catch {
            Self.warn(error)
            return false
        }
    }

    private static func warn(_ error: Error) {
        Toast.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill")
    }

    static var isRedacting: Bool { open.contains { $0.model.isRedacting } }

    /// Quitting doesn't close windows, so the edits have to be kept here. False when some
    /// weren't, the first time: then you've seen the warning, and quitting again goes through.
    static func keepOpenEdits() -> Bool {
        open.map { $0.applyBeforeClosing(quitting: true) }.allSatisfy { $0 }
    }

    private func applyBeforeClosing(quitting: Bool = false) -> Bool {
        if apply(quitting: quitting) || warnedOnClose { return true }
        warnedOnClose = true
        return false
    }

    /// Runs `action` once a running Redact scan has covered what it found. Without the wait,
    /// Redact followed by a quick ⌘⏎ or ⌘C exports the secrets uncovered.
    private func afterRedaction(_ action: @escaping () -> Void) {
        guard let scan = model.redaction else { return action() }
        Task {
            // A failed scan has covered nothing, and `redact` says so. Stop here: the next
            // press goes through, but only after the warning.
            guard (try? await scan.value) != nil else { return }
            action()
        }
    }

    /// Closes the window, keeping the edits — after a running scan. Asking twice closes once.
    private func finish() {
        afterRedaction { [self] in if isVisible || isMiniaturized, applyBeforeClosing() { close() } }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.isRedacting else { return applyBeforeClosing() }
        finish()
        return false
    }

    private func copyImage() {
        afterRedaction { [self] in
            guard apply() else { return }
            model.capture.copy()
            Toast.show("Copied to clipboard")
        }
    }

    private func save() {
        afterRedaction { [self] in
            guard apply() else { return }
            do {
                let url = try model.capture.save()
                Toast.show("Saved to \(url.deletingLastPathComponent().lastPathComponent)", symbol: "square.and.arrow.down.fill")
            } catch { Self.warn(error) }
        }
    }

    private func upload() {
        afterRedaction { [self] in
            guard apply() else { return }
            Uploader.share(model.capture)
        }
    }

    private func pin() {
        afterRedaction { [self] in
            guard apply() else { return }
            onPin(model.capture)
        }
    }

    private func copyText() {
        Task {
            let text: String
            do {
                _ = try await model.redaction?.value
                text = try await model.recognizedText()
            } catch { return Self.warn(error) }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            Toast.show(text.isEmpty ? "No text found" : "Copied \(text.split(whereSeparator: \.isWhitespace).count) words",
                       symbol: text.isEmpty ? "text.magnifyingglass" : "text.viewfinder")
        }
    }

    private func redact() {
        Task {
            let result: EditorModel.Redaction
            do { result = try await model.autoRedact() } catch {
                AppDelegate.failedRedactions += 1
                return Toast.show("\(error.localizedDescription) — nothing was covered", symbol: "exclamationmark.triangle.fill")
            }
            let count = result.covered
            Toast.show(count == 0 ? (result.found == 0 ? "Nothing sensitive found" : "Already covered") : "Redacted \(count) item\(count == 1 ? "" : "s")",
                       symbol: count == 0 ? "checkmark.shield" : "eye.slash.fill")
        }
    }

    func windowWillClose(_ notification: Notification) {
        // Already done, unless something closed the window directly.
        if !warnedOnClose { _ = apply() }
        Self.open.removeAll { $0 === self }
    }
}

struct EditorActions {
    let copy: () -> Void
    let save: () -> Void
    let pin: () -> Void
    let copyText: () -> Void
    let redact: () -> Void
    let upload: () -> Void
    let done: () -> Void
}

private struct EditorToolbar: View {
    @ObservedObject var model: EditorModel
    let actions: EditorActions
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(Tool.allCases) { tool in
                    ToolbarIcon(symbol: tool.symbol, active: model.tool == tool, namespace: selection) {
                        withAnimation(Motion.spring) { model.tool = tool }
                    }
                    .help("\(tool.title) (\(tool.key.uppercased()))")
                }
            }
            // Also when the tool changes by its key (A, R, O…), not only by a click.
            .animation(Motion.spring, value: model.tool)
            divider
            // One swatch that opens the palette: eight loose dots cost more toolbar than they're worth.
            Menu {
                ForEach(RGBA.palette, id: \.self) { c in
                    Button { withAnimation(Motion.spring) { model.color = c } } label: {
                        Label { Text(c.name) } icon: { Image(nsImage: Self.swatch(c, selected: model.color == c)) }
                    }
                }
            } label: {
                Image(nsImage: Self.swatch(model.color, selected: false))
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Color")
            divider
            HStack(spacing: 2) {
                ForEach(StrokeSize.allCases) { s in
                    Button { withAnimation(Motion.spring) { model.size = s } } label: {
                        Circle().frame(width: 4 + s.rawValue, height: 4 + s.rawValue)
                            .frame(width: 26, height: 26)
                            .background {
                                if model.size == s {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.1))
                                        .matchedGeometryEffect(id: "size", in: selection)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .help("Stroke \(s == .small ? "thin" : s == .medium ? "medium" : "thick")")
                }
            }
            divider
            Button(action: actions.redact) {
                Label(model.isRedacting ? "Scanning…" : "Redact", systemImage: "eye.slash")
            }
            .disabled(model.isRedacting)
            .help("Find and cover emails, phone numbers, IBANs, card numbers, API keys and tokens — on-device")
            Menu {
                Button("None") { model.backdrop = nil }
                ForEach(Backdrop.presets.indices, id: \.self) { i in
                    Button(["Sunset", "Violet", "Ocean", "Graphite", "Paper"][i]) { model.backdrop = i }
                }
            } label: {
                Image(systemName: "photo.artframe")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Background")

            Spacer(minLength: 8)

            iconButton("arrow.uturn.backward", help: "Undo (⌘Z)", active: false, action: model.undo).disabled(!model.document.canUndo)
            iconButton("arrow.uturn.forward", help: "Redo (⇧⌘Z)", active: false, action: model.redo).disabled(!model.document.canRedo)
            iconButton("text.viewfinder", help: "Copy text (OCR)", active: false, action: actions.copyText)
            if Uploader.isConfigured {
                iconButton("link", help: "Upload and copy link", active: false, action: actions.upload)
            }
            iconButton("pin", help: "Pin to screen", active: false, action: actions.pin)
            iconButton("square.and.arrow.down", help: "Save (⌘S)", active: false, action: actions.save)
            iconButton("doc.on.doc", help: "Copy (⌘C)", active: false, action: actions.copy)
            Button("Done", action: actions.done)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 12)
        .frame(maxHeight: .infinity)
        .controlSize(.regular)
    }

    private var divider: some View { Divider().frame(height: 22) }

    /// A color dot as a non-template image, so menus show the color instead of tinting it.
    private static func swatch(_ c: RGBA, selected: Bool) -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: false) { rect in
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
            NSColor(cgColor: c.cgColor)?.setFill()
            dot.fill()
            NSColor.labelColor.withAlphaComponent(selected ? 0.9 : 0.2).setStroke()
            dot.lineWidth = selected ? 2 : 0.5
            dot.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }

    private func iconButton(_ symbol: String, help: String, active: Bool, action: @escaping () -> Void) -> some View {
        ToolbarIcon(symbol: symbol, active: active, namespace: nil, action: action).help(help)
    }
}

/// Hover state lives in an object: `@State` is a macro that needs full Xcode (see CardState).
@MainActor
private final class HoverState: ObservableObject {
    @Published var inside = false
}

/// A toolbar icon like the ones in native apps: a soft plate on hover, the accent plate when
/// selected — and with a namespace, the selection plate slides from tool to tool.
private struct ToolbarIcon: View {
    let symbol: String
    let active: Bool
    let namespace: Namespace.ID?
    let action: () -> Void
    @StateObject private var hover = HoverState()
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 28)
                .foregroundStyle(active ? Color.white : Color.primary)
                .background {
                    if active {
                        plate(Color.accentColor)
                    } else if hover.inside, isEnabled {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.08))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { inside in withAnimation(Motion.quick) { hover.inside = inside } }
    }

    @ViewBuilder private func plate(_ color: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color)
        if let namespace { shape.matchedGeometryEffect(id: "tool", in: namespace) } else { shape }
    }
}
