# Marginalia

![Marginalia: select a passage, ask about it and save the answer into the PDF](demo.gif)

*A drawing that shows how it works, not a screen recording.*

Marginalia is a small macOS menu bar app for reading PDFs. Select a passage in your PDF reader, ask a question about it, and save the answer into the PDF as a comment.

## What it does

- **Ask about a passage.** Select text in PDF Expert, Preview, Skim, Readest or Acrobat, then press ⌃⌥A, click the floating cloud, or choose Services › Ask Marginalia from the right-click menu.
- **Save to the PDF.** Save one answer, several chosen answers, or a summary of the conversation as a coloured note on the page where the passage is.
- **Facts about the whole PDF.** Press ⌃⌥A with nothing selected to see pages, words per section, figures and tables, the most-used terms, a word search, the most-cited works and authors, reference years, sentence length and the longest sentences. These are counted on your Mac without AI, and you can add them as a note on the first page.
- **Choose the engine.** Apple Intelligence or Ollama run on your Mac. Claude, Gemini and Groq run in the cloud with your own API key.

## Requirements

- macOS 14 or later
- Xcode 16 or later to build
- Accessibility permission, so Marginalia can read the selected text and the reader's window

## Building

1. Open `Marginalia.xcodeproj` in Xcode.
2. Under Signing & Capabilities, choose your own team.
3. Build and run. For everyday use, copy the built app into `/Applications`.

## Privacy

- **Local by default.** With Apple Intelligence or Ollama, nothing leaves your Mac.
- **Cloud engines.** With Claude, Gemini or Groq, the selected passage, nearby text from the PDF and your questions are sent to that company under your own API key. Their own privacy terms then apply.
- **API keys.** Keys are stored in the macOS Keychain, never in files or in the code.
- **The log.** Marginalia keeps a log at `~/Library/Logs/Marginalia.log` to help find problems. It holds file paths and the first words of questions and answers. Only your user account can read it, and it is trimmed when it grows past 500 KB.
- **Your PDFs.** Before writing a note, Marginalia saves a backup copy of the PDF in `~/Library/Application Support/Marginalia/Backups` and keeps the last five for each file.
- **No tracking.** There is no analytics and no telemetry.

## Licence

MIT. See [LICENSE](LICENSE).
