import AppKit
import SwiftUI
import LedgeCore

/// One filed download: its icon, its name, the folder it went into, and the
/// undo arrow.
///
/// The row is also the drag source — the whole point of the shelf is that the
/// file stays reachable, so dragging the row hands the real file to whatever
/// app is underneath.
///
/// `isPresent` is handed in by `ShelfView` rather than read here. It is a
/// filesystem read, done once per visible row, and the shelf has to open the
/// instant the menu bar icon is clicked.
///
/// The stall this actually avoids is an unresponsive *network* mount, where a
/// stat blocks until the mount times out. It is deliberately no longer claimed
/// for "a disconnected volume": a detached local volume was measured answering
/// in 0.0023 s, so for that case this sweep is precautionary rather than
/// load-bearing. Said the old way, the justification was disprovable in thirty
/// seconds — which is an invitation to delete the code it defends.
struct ShelfRow: View {
    let record: MoveRecord
    /// Whether the file was there as of the shelf's last sweep. Drives how the
    /// row *looks*; never the gate on what it *does* — see `isStillThere()`.
    let isPresent: Bool
    /// The project this row was filed under, when it was filed under one.
    /// Nil for everything filed into a watched folder.
    let projectName: String?
    let onUndo: () -> Void

    @State private var isHovered = false

    /// Where the file went, read as a trail rather than a single folder name.
    ///
    /// `relativeFolder` used to be `to.deletingLastPathComponent().lastPathComponent`,
    /// which for `Downloads/Images/PNG/x.png` said only "PNG" — the least
    /// informative half of the answer, and ambiguous the moment two categories
    /// both subdivide by extension. `record.from` is the folder the file was
    /// found in, so the components below it are exactly the trail Ledge chose.
    ///
    /// Project mode files *outside* `from` on purpose (spec §13), so the prefix
    /// check fails there and the last component is used. That is a fallback,
    /// not a bug: the destination header already names the project.
    private var destinationTrail: String {
        let folder = record.to.deletingLastPathComponent().standardizedFileURL
        let root = record.from.standardizedFileURL
        let parts = folder.pathComponents
        let rootParts = root.pathComponents
        guard parts.count > rootParts.count,
              Array(parts.prefix(rootParts.count)) == rootParts
        else { return folder.lastPathComponent }
        return parts.dropFirst(rootParts.count).joined(separator: " · ")
    }

    /// When the file was filed.
    ///
    /// Not `Text(_:format: .relative(presentation: .numeric))`, which is what
    /// this was: a record seconds old renders as **"in 0 seconds"** — the wrong
    /// unit, rounded to zero, and pointing into the future. Seen on the first
    /// real run, on every fresh row.
    ///
    /// Anything under a minute is "now", which is both true and the only phrase
    /// that does not go stale while it is being read. Above that the formatter
    /// has a unit worth naming.
    ///
    /// Computed rather than bound, so it no longer re-renders every second for
    /// a panel that is usually closed; the shelf recomputes when it opens,
    /// which is the only moment anyone can see it.
    private var filedWhen: String {
        let age = Date.now.timeIntervalSince(record.date)
        guard age >= 60 else { return String(localized: "now") }
        return Self.relative.localizedString(for: record.date, relativeTo: .now)
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    /// Whether the file is there *now*, re-read at gesture time rather than
    /// trusted from `isPresent`, which may be a sweep out of date.
    ///
    /// This check is load-bearing, and that is measured rather than assumed.
    /// The `NSURL` the drag writes to the pasteboard is whatever URL it is
    /// given; nothing on the way touches the filesystem. The item providers
    /// that came before it were no better: `NSItemProvider(contentsOf:)` was
    /// checked on 2026-09-01 against a missing file with a known extension,
    /// with no extension, with an unknown extension, and with no parent
    /// directory at all, and every one produced a non-nil provider advertising
    /// `public.file-url`. So nothing downstream catches a stale row; without
    /// this the drag hands the drop target a dangling URL. Do not simplify it
    /// away on the reasonable-looking grounds that a drag of a missing file
    /// would fail by itself. It does not.
    ///
    /// `isPresent` short-circuits it, which also keeps the common stale case
    /// from touching the filesystem on the main actor at all.
    ///
    /// `FileEntry.exists` rather than `fileExists` so this agrees with what the
    /// mover and undo mean by "there": a dangling symlink is an entry the rest
    /// of the app will happily move, and refusing to drag or reveal it here
    /// would be the row disagreeing with its own undo button.
    private func isStillThere() -> Bool {
        isPresent && FileEntry.exists(atPath: record.to.path)
    }

    /// Badge, name and metadata: the part of the row you pick up.
    private var label: some View {
        HStack(spacing: Theme.Space.iconGap) {
            TypeBadge(fileExtension: record.to.pathExtension)
                .opacity(isPresent ? 1 : 0.35)
                .grayscale(isPresent ? 0 : 1)

            VStack(alignment: .leading, spacing: Theme.Space.nameToMeta) {
                Text(record.originalName)
                    .rowName()
                    .foregroundStyle(isPresent
                                     ? AnyShapeStyle(.primary)
                                     : AnyShapeStyle(Theme.Colour.textSecondary))
                    .lineLimit(1)
                    .truncationMode(.middle)

                // Destination, subdivision and time are peers in one line that
                // truncates from the tail, so time degrades first — it is the
                // least load-bearing of the three. The rejected alternative gave
                // time its own right-aligned slot, which put three claims on one
                // edge and lost the argument to Turkish.
                Text(metadata)
                    .rowMeta(isPresent
                             ? AnyShapeStyle(Theme.Colour.textSecondary)
                             : AnyShapeStyle(Theme.Colour.textTertiary))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)
        }
    }

    var body: some View {
        HStack(spacing: Theme.Space.iconGap) {
            label
                .contentShape(Rectangle())
                // Drag and click are both AppKit's, not SwiftUI's — see
                // `FileDragSource`. The undo button sits outside this overlay
                // so it keeps its own clicks.
                .overlay {
                    FileDragSource(url: record.to,
                                   canDrag: isStillThere,
                                   onClick: reveal)
                }

            Button(action: onUndo) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(
                        Circle().fill(isHovered ? Theme.Colour.hoverStrong : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            // Secondary at rest, primary on hover. What hover changes is
            // emphasis, never existence: this is a real focusable button with a
            // focus ring, and someone driving the app from the keyboard must be
            // able to reach it.
            .foregroundStyle(isHovered
                             ? AnyShapeStyle(.primary)
                             : AnyShapeStyle(Theme.Colour.textSecondary))
            .opacity(isPresent ? 1 : 0.3)
            .help(String(localized: "Undo this move"))
            .disabled(!isPresent)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 7)
        // The chip. A present row is an object you can pick up; a stale one
        // loses its fill, its border and its shadow, because flat reads as
        // inert and that is exactly what it is.
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .fill(isPresent ? Theme.Colour.chipFill : Color.clear)
        }
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .stroke(isPresent ? Theme.Colour.chipBorder : Color.clear, lineWidth: 1)
        }
        // The token, not the numbers: these were right, and staying right
        // means changing with the rest of the scale rather than beside it.
        // A stale row keeps the geometry and drops the colour.
        .shadow(color: .black.opacity(isPresent ? Theme.Shadow.row.opacity : 0),
                radius: Theme.Shadow.row.radius, y: Theme.Shadow.row.y)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private func reveal() {
        // A stale row does nothing. Revealing it would open the parent
        // folder, which is precisely where the file no longer is.
        guard isStillThere() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([record.to])
    }

    /// Destination, subdivision and time in one line — or, when the file is
    /// gone, the status in the destination's place.
    ///
    /// `destinationTrail` already joins the folders below the watched root with
    /// `·`, so appending time with the same separator keeps one grammar for the
    /// whole line rather than two.
    private var metadata: String {
        guard isPresent else {
            return "\(String(localized: "Moved or deleted")) · \(filedWhen)"
        }
        return "\(projectName ?? destinationTrail) · \(filedWhen)"
    }
}

/// The row's drag source and click target, done in AppKit.
///
/// This used to be SwiftUI's `.onDrag`, and that leaked disk. Every drag out
/// of the shelf went through SwiftUI's item-provider bridge, which hands the
/// drop target a *copy* of the file in a
/// `~/Library/Caches/com.apple.SwiftUI.Drag-<UUID>/` folder rather than the
/// file itself — and never cleans it up. Found on 2026-11-09:
/// 193 such folders, 16 GB, holding full copies of files the shelf had filed
/// (a 4K video among them). Narrowing the provider to `public.file-url`
/// (0bb967b) was the fix for a different copy; whatever the provider
/// registers, it still goes through the bridge.
///
/// So the drag skips SwiftUI entirely: an `NSURL` written straight to the
/// pasteboard by `beginDraggingSession`, which is exactly what a drag out of
/// Finder is. No provider, no bridge, no copy left behind. Do not move this back to
/// `.onDrag` or `.draggable` for tidiness.
///
/// The click lives here too because the view takes the mouse: a mouse-up with
/// no drag in between is a click, and SwiftUI's tap gesture underneath would
/// never see it.
private struct FileDragSource: NSViewRepresentable {
    let url: URL
    let canDrag: @MainActor () -> Bool
    let onClick: @MainActor () -> Void

    func makeNSView(context: Context) -> SourceView {
        let view = SourceView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SourceView, context: Context) {
        view.url = url
        view.canDrag = canDrag
        view.onClick = onClick
    }

    final class SourceView: NSView, NSDraggingSource {
        var url: URL?
        var canDrag: @MainActor () -> Bool = { false }
        var onClick: @MainActor () -> Void = {}

        /// The mouse-down a drag or click would start from; nil once a drag
        /// has begun, so the mouse-up that ends it is not also a click.
        private var pressed: NSEvent?

        /// How far the pointer travels before a press becomes a drag. Below
        /// it, a slightly shaky click is still a click.
        private static let dragThreshold: CGFloat = 3

        /// The shelf is a panel that is often not key when the pointer
        /// arrives; the first press should drag, not just focus it.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            pressed = event
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = pressed else { return }
            let dx = event.locationInWindow.x - start.locationInWindow.x
            let dy = event.locationInWindow.y - start.locationInWindow.y
            guard hypot(dx, dy) >= Self.dragThreshold else { return }
            pressed = nil
            // Re-read at gesture time; a stale row does not drag.
            guard let url, canDrag() else { return }

            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            let side: CGFloat = 32
            let point = convert(start.locationInWindow, from: nil)
            item.setDraggingFrame(
                NSRect(x: point.x - side / 2, y: point.y - side / 2,
                       width: side, height: side),
                contents: icon
            )
            beginDraggingSession(with: [item], event: start, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            defer { pressed = nil }
            guard pressed != nil else { return }
            onClick()
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            // Copy, and only copy. Offering `.move` as Finder does would let a
            // drop on the Desktop — same volume, so Finder's default is a move
            // — take the file out of the folder it was filed into, and the
            // row's undo with it. Nothing inside the app accepts a drop.
            context == .outsideApplication ? .copy : []
        }

        /// Without this a held ⌘ or ⌥ can narrow the mask to an operation that
        /// is not on offer, and the drop is refused instead of copying.
        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    }
}
