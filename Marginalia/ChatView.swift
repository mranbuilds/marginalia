import SwiftUI
import AppKit

struct ChatView: View {
    @ObservedObject var session: ChatSession
    @FocusState private var inputFocused: Bool
    @State private var showingQuestions = false

    private let quickQuestions = QuickQuestions.load().filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            messages
            Divider()
            composer
        }
        .frame(minWidth: 420, minHeight: 520)
        .sheet(isPresented: $session.showingNoteEditor) {
            NoteEditor(session: session)
        }
        .onAppear { inputFocused = true }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "doc.text")
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.documentName)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(session.documentFolder)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    if !session.modelName.isEmpty {
                        Text(session.modelName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 6) {
                        Button("Facts") { FactsWindows.show(url: session.documentURL) }
                            .controlSize(.small)
                            .help("Exact counts for this PDF: words per section, figures, tables, references and terms")
                        Button("Wrong file?") { session.chooseDifferentFile() }
                            .controlSize(.small)
                            .disabled(session.isBusy)
                    }
                    Text("⌃⌥A to ask · with nothing selected: facts")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .help("Select text in your PDF reader and press Control, Option, A. Press it with nothing selected to see facts about the whole PDF.")
                }
            }
            ScrollView {
                Text(session.passage)
                    .font(.callout)
                    .italic()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 96)
            .padding(8)
            .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            if !session.status.isEmpty {
                Text(session.status)
                    .font(.caption)
                    .foregroundStyle(session.saved ? Color.green : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if session.entries.isEmpty {
                        questionList("Ask about the passage, or start with:")
                    }
                    ForEach(session.entries) { entry in
                        MessageBubble(entry: entry, busy: session.isBusy)
                            .id(entry.id)
                        if entry.role == "assistant", !session.isBusy, !ChatSession.visible(entry.text).isEmpty {
                            HStack(spacing: 10) {
                                Button {
                                    session.saveAnswers([entry.id])
                                } label: {
                                    Label("Save to PDF", systemImage: "square.and.arrow.down")
                                }
                                Toggle("Select", isOn: Binding(
                                    get: { session.picked.contains(entry.id) },
                                    set: { _ in session.togglePick(entry.id) }
                                ))
                                .toggleStyle(.checkbox)
                            }
                            .font(.caption)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                        }
                    }
                    if session.canGoFurther {
                        HStack(spacing: 8) {
                            Button {
                                session.goFurther()
                            } label: {
                                Label("Go further", systemImage: "arrow.down.right.circle")
                            }
                            Button {
                                showingQuestions.toggle()
                            } label: {
                                Label(showingQuestions ? "Hide questions" : "Back to questions", systemImage: "list.bullet")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if session.lastFailed {
                        HStack(spacing: 8) {
                            Button {
                                session.retry()
                            } label: {
                                Label("Try again", systemImage: "arrow.clockwise")
                            }
                            Button {
                                showingQuestions.toggle()
                            } label: {
                                Label(showingQuestions ? "Hide questions" : "Back to questions", systemImage: "list.bullet")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if showingQuestions && (session.canGoFurther || session.lastFailed) {
                        questionList("Ask another:")
                            .id("questions")
                    }
                }
                .padding(12)
            }
            .onChange(of: session.entries) { _, entries in
                showingQuestions = false
                if let last = entries.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
            .onChange(of: showingQuestions) { _, shown in
                if shown {
                    withAnimation { proxy.scrollTo("questions", anchor: .bottom) }
                }
            }
        }
    }

    private func questionList(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(quickQuestions) { question in
                Button {
                    showingQuestions = false
                    session.askQuick(question)
                } label: {
                    HStack(spacing: 6) {
                        if let type = question.noteType {
                            Circle().fill(type.swatch).frame(width: 8, height: 8)
                        }
                        Text(question.text)
                    }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask a question…", text: $session.input, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    .onSubmit { session.send() }
                if session.isBusy {
                    Button("Stop") { session.stop() }
                } else {
                    Button("Send") { session.send() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(session.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            HStack {
                Text(session.canSummarize || session.isBusy ? "Return sends. Option-Return adds a line." : "Ask a question first; saving to the PDF unlocks after the first answer.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                if !session.picked.isEmpty {
                    Button {
                        session.saveAnswers(session.picked)
                    } label: {
                        Label("Save selected (\(session.picked.count))", systemImage: "checklist")
                    }
                    .disabled(session.isBusy)
                }
                Button {
                    session.summarize()
                } label: {
                    Label("Summarize & Save to PDF", systemImage: "square.and.pencil")
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(!session.canSummarize)
            }
        }
        .padding(12)
    }
}

struct MessageBubble: View {
    let entry: ChatEntry
    let busy: Bool

    var body: some View {
        let isUser = entry.role == "user"
        let shown = ChatSession.visible(entry.text)
        HStack {
            if isUser { Spacer(minLength: 40) }
            Group {
                if shown.isEmpty && busy {
                    ProgressView().controlSize(.small)
                } else {
                    Text(Self.render(shown))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .background(
                isUser ? Color.purple.opacity(0.18) : (entry.role == "error" ? Color.red.opacity(0.12) : Color.secondary.opacity(0.10)),
                in: RoundedRectangle(cornerRadius: 10)
            )
            if !isUser { Spacer(minLength: 40) }
        }
    }

    static func render(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

struct NoteEditor: View {
    @ObservedObject var session: ChatSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Note to attach to the passage")
                .font(.headline)
            Text("Edit it as you like. It will be saved inside the PDF as a comment on the highlighted passage.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text("Type")
                    .font(.callout)
                ForEach(NoteType.allCases) { type in
                    Button {
                        session.noteType = type
                    } label: {
                        HStack(spacing: 5) {
                            Circle().fill(type.swatch).frame(width: 10, height: 10)
                            Text(type.label)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(session.noteType == type ? type.swatch.opacity(0.35) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(session.noteType == type ? type.swatch : Color.secondary.opacity(0.3))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("Changed the type? Click Regenerate to refocus the note.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            TextEditor(text: $session.draftNote)
                .font(.body)
                .frame(minHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            if !session.located {
                HStack {
                    Text("The passage could not be found in the file, so the note will go at the top of page")
                    TextField("", text: $session.fallbackPageText)
                        .frame(width: 60)
                        .textFieldStyle(.roundedBorder)
                }
                .font(.callout)
            }
            if !session.status.isEmpty {
                Text(session.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Regenerate") { session.summarize() }
                    .disabled(session.isBusy)
                Spacer()
                Button("Cancel") { session.showingNoteEditor = false }
                    .keyboardShortcut(.cancelAction)
                Button("Write to PDF") { session.writeNote() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .disabled(session.isBusy || session.draftNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 540)
    }
}

final class ChatWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    private let session: ChatSession
    private var defaultsObserver: NSObjectProtocol?

    init(session: ChatSession) {
        self.session = session
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Marginalia · " + session.documentName
        panel.level = Self.windowLevel
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentViewController = NSHostingController(rootView: ChatView(session: session))
        panel.setContentSize(NSSize(width: 460, height: 640))
        super.init(window: panel)
        panel.delegate = self
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak panel] _ in
            let level = ChatWindowController.windowLevel
            if let panel, panel.level != level { panel.level = level }
        }
    }

    required init?(coder: NSCoder) { return nil }

    static var windowLevel: NSWindow.Level {
        (UserDefaults.standard.object(forKey: SettingsKeys.alwaysOnTop) as? Bool ?? true) ? .floating : .normal
    }

    func present(slot: Int = 0) {
        guard let window else { return }
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main {
            let visible = screen.visibleFrame
            let size = window.frame.size
            let step = CGFloat(slot % 4) * 28
            window.setFrameOrigin(NSPoint(x: visible.maxX - size.width - 24 - step, y: visible.maxY - size.height - 24 - step))
        }
        NSApp.activate(ignoringOtherApps: true)
        CloudFloat.open(window)
    }

    func windowWillClose(_ notification: Notification) {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        session.stop()
        onClose?()
    }
}
