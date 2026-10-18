import AppKit

/// Brief message at the bottom of the gallery ("Moved 3 photos to Trash  Undo").
final class HUDView: NSVisualEffectView {
    private let label = NSTextField(labelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private var action: (() -> Void)?
    private var hideTimer: Timer?

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        alphaValue = 0
        isHidden = true

        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        button.isBordered = false
        button.font = .systemFont(ofSize: 13, weight: .semibold)
        button.contentTintColor = .controlAccentColor
        button.target = self
        button.action = #selector(buttonPressed)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stack = NSStackView(views: [label, button])
        stack.orientation = .horizontal
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 9, left: 16, bottom: 9, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var text: String { label.stringValue }

    func show(_ text: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        label.stringValue = text
        button.title = actionTitle ?? ""
        button.isHidden = actionTitle == nil
        self.action = action
        hideTimer?.invalidate()
        isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            animator().alphaValue = 1
        }
        let duration: TimeInterval = actionTitle == nil ? 1.8 : 5
        hideTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: actionTitle.map { "\(text). \($0) available." } ?? text,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    func dismiss() {
        hideTimer?.invalidate()
        hideTimer = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.alphaValue == 0 else { return }
                self.isHidden = true
            }
        })
    }

    @objc private func buttonPressed() {
        let action = self.action
        dismiss()
        action?()
    }
}

/// Centered message shown instead of the gallery when there is nothing to show.
final class EmptyStateView: NSView {
    enum State: Equatable {
        case noFolder
        case loading
        case noPhotos(folder: String, canIncludeSubfolders: Bool)
        case missing(folder: String)
        case unreadable(folder: String)
    }

    var onOpenFolder: (() -> Void)?
    var onIncludeSubfolders: (() -> Void)?

    private let symbol = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let secondary = NSButton(title: "", target: nil, action: nil)
    private let spinner = NSProgressIndicator()

    override init(frame: NSRect) {
        super.init(frame: frame)
        symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 46, weight: .light)
        symbol.contentTintColor = .tertiaryLabelColor
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.textColor = .labelColor
        title.alignment = .center
        message.font = .systemFont(ofSize: 13)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.preferredMaxLayoutWidth = 340
        primary.bezelStyle = .rounded
        primary.keyEquivalent = "\r"
        primary.controlSize = .large
        primary.target = self
        primary.action = #selector(primaryPressed)
        secondary.bezelStyle = .rounded
        secondary.controlSize = .large
        secondary.target = self
        secondary.action = #selector(secondaryPressed)
        spinner.style = .spinning
        spinner.controlSize = .regular

        let buttons = NSStackView(views: [secondary, primary])
        buttons.spacing = 10
        let stack = NSStackView(views: [symbol, spinner, title, message, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(16, after: symbol)
        stack.setCustomSpacing(18, after: message)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -16),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
        ])
        set(.noFolder)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func set(_ state: State) {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        symbol.isHidden = false
        primary.isHidden = false
        secondary.isHidden = true
        message.isHidden = false
        switch state {
        case .noFolder:
            setSymbol("photo.on.rectangle.angled")
            title.stringValue = "Open a Folder"
            message.stringValue = "Choose any folder of photos, or drag one here. Nothing is imported or copied."
            primary.title = "Open Folder…"
        case .loading:
            symbol.isHidden = true
            spinner.isHidden = false
            spinner.startAnimation(nil)
            title.stringValue = "Reading Folder…"
            message.isHidden = true
            primary.isHidden = true
        case .noPhotos(let folder, let canIncludeSubfolders):
            setSymbol("photo.badge.exclamationmark")
            title.stringValue = "No Photos in “\(folder)”"
            message.stringValue = canIncludeSubfolders
                ? "This folder has no images of its own. Its subfolders might."
                : "There are no images here that macOS can open."
            primary.title = "Open Another Folder…"
            if canIncludeSubfolders {
                secondary.isHidden = false
                secondary.title = "Include Subfolders"
            }
        case .missing(let folder):
            setSymbol("folder.badge.questionmark")
            title.stringValue = "“\(folder)” Is Gone"
            message.stringValue = "The folder was moved, renamed or deleted."
            primary.title = "Open Folder…"
        case .unreadable(let folder):
            setSymbol("lock")
            title.stringValue = "Can’t Read “\(folder)”"
            message.stringValue = "Pinecone Gallery doesn’t have permission to open this folder. Allow access in System Settings › Privacy & Security, or choose another folder."
            primary.title = "Open Folder…"
        }
    }

    private func setSymbol(_ name: String) {
        symbol.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    @objc private func primaryPressed() { onOpenFolder?() }
    @objc private func secondaryPressed() { onIncludeSubfolders?() }
}
