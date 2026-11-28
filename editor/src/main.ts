import {
  InkKitEditor,
  InkKitError,
  type ClipboardOutput,
  type ConvertedDocument,
  type DocumentInput,
  type DiagnosticReport,
  type DocumentSnapshot,
  type FileAdapter,
  type FilePresentation,
  type FileReference,
  type FormatCommand,
  type FindSession,
  type FormatOptions,
  type KeyInput,
  type TableCommand,
  type WikiLinkAdapter,
  canOpenLink,
  normalizeLinkAddress,
} from "@aicayzer/inkkit";
import "@aicayzer/inkkit/style.css";
import "./style.css";

function post(message: Record<string, unknown>): void {
  const host = (
    window as unknown as {
      webkit?: {
        messageHandlers?: { host?: { postMessage(message: unknown): void } };
      };
    }
  ).webkit?.messageHandlers?.host;
  if (host) host.postMessage(message);
}

// Plain text stays in the native text view, so the editor offers Markdown and RTF.
const formats = ["md", "rtf"] as const;
type HostFormat = (typeof formats)[number];

// RTF documents cross the bridge as JSON text, which the native side reads with InkKitRTF.
function documentInput(
  source: string,
  generation: number,
  documentId: string,
  format: HostFormat,
): DocumentInput<HostFormat> {
  return format === "rtf"
    ? { format, document: JSON.parse(source), generation, documentId }
    : { format, text: source, generation, documentId };
}
function bridged(snapshot: DocumentSnapshot<HostFormat>) {
  return snapshot.format === "rtf"
    ? { ...snapshot, document: JSON.stringify(snapshot.document) }
    : snapshot;
}
function bridgedConversion(converted: ConvertedDocument) {
  return converted.format === "rtf"
    ? {
        format: converted.format,
        document: JSON.stringify(converted.document),
        lost: converted.lost,
      }
    : { format: converted.format, text: converted.text, lost: converted.lost };
}

const root = document.getElementById("editor");
if (!root) throw new Error("editor root missing");
type DocumentContext = { documentId: string; generation: number };
let documentContext: DocumentContext | undefined;
let finder: FindSession | undefined;
let diagnosticsReader: (() => DiagnosticReport) | undefined;
const errorContexts = new WeakMap<InkKitError, DocumentContext>();
const clipboardReplies = new Map<
  string,
  { resolve(): void; reject(error: Error): void }
>();
// InkKit describes degraded clipboard output in the result and does not raise an error for it.
function warnIfDegraded(output: ClipboardOutput): void {
  if (output.diagrams.some((diagram) => diagram.error))
    post({
      type: "editorWarning",
      code: "diagram-unavailable",
      source: "clipboard",
      documentId: output.documentId,
      generation: output.generation,
    });
  if (output.images.some((image) => image.error))
    post({
      type: "editorWarning",
      code: "image-unavailable",
      source: "clipboard",
      documentId: output.documentId,
      generation: output.generation,
    });
}
function writeClipboard(output: ClipboardOutput): Promise<void> {
  warnIfDegraded(output);
  const requestId = crypto.randomUUID();
  return new Promise((resolve, reject) => {
    const rejectScoped = (error: Error) => {
      const failure = new InkKitError("clipboard-unavailable", error.message, {
        cause: error,
      });
      errorContexts.set(failure, {
        documentId: output.documentId,
        generation: output.generation,
      });
      reject(failure);
    };
    const timeout = setTimeout(() => {
      clipboardReplies.delete(requestId);
      rejectScoped(new Error("Clipboard write timed out"));
    }, 15000);
    clipboardReplies.set(requestId, {
      resolve() {
        clearTimeout(timeout);
        resolve();
      },
      reject(error) {
        clearTimeout(timeout);
        rejectScoped(error);
      },
    });
    post({
      type: "writeClipboard",
      requestId,
      documentId: output.documentId,
      generation: output.generation,
      text: output.text,
      html: output.html,
    });
  });
}
// PadPad shows images and wiki links, and never adds images. Native code finds and reads files, fetches remote
// images and serves them through its own scheme, so the page never reaches the network or the disk.
type ReferenceContext = { documentId: string; generation: number };
async function askNative(
  message: Record<string, unknown>,
): Promise<Record<string, unknown>> {
  const handler = (
    window as unknown as {
      webkit?: {
        messageHandlers?: {
          references?: { postMessage(message: unknown): Promise<unknown> };
        };
      };
    }
  ).webkit?.messageHandlers?.references;
  if (!handler) throw new Error("The file bridge is unavailable");
  const answer = await handler.postMessage(message);
  if (typeof answer !== "object" || answer === null)
    throw new Error("The file bridge sent no answer");
  return answer as Record<string, unknown>;
}
function fileRequest(reference: FileReference, context: ReferenceContext) {
  return {
    kind: reference.kind,
    target: reference.target,
    label: reference.label ?? null,
    documentId: context.documentId,
    generation: context.generation,
  };
}
function fromBase64(text: string): Uint8Array {
  const binary = atob(text);
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index++)
    bytes[index] = binary.charCodeAt(index);
  return bytes;
}
// InkKit checks every presentation, so native answers pass through as they are.
const files: FileAdapter = {
  async resolve(reference, context) {
    const answer = await askNative({
      action: "resolve",
      ...fileRequest(reference, context),
    });
    return answer as unknown as FilePresentation;
  },
  async exportImage(reference, context) {
    const answer = await askNative({
      action: "export",
      ...fileRequest(reference, context),
    });
    if (typeof answer.bytes !== "string" || typeof answer.mimeType !== "string")
      throw new Error("The image has no bytes");
    return {
      bytes: fromBase64(answer.bytes),
      mimeType: answer.mimeType,
      ...(typeof answer.filename === "string" && answer.filename
        ? { filename: answer.filename }
        : {}),
    };
  },
  // A placeholder's Allow Access button and a card's Open button.
  open(reference, context) {
    post({ type: "openFile", ...fileRequest(reference, context) });
  },
};
const wikiLinks: WikiLinkAdapter = {
  open(reference, context) {
    post({
      type: "openWikiLink",
      target: reference.target,
      documentId: context.documentId,
      generation: context.generation,
    });
  },
};
// InkKit leaves dropped image files to a host with a file adapter. PadPad never adds images, so it refuses them as
// InkKit refuses them for a host without one: the document stays as it is, and the person is told.
const imageName = /\.(png|jpe?g|gif|webp|avif|bmp|tiff?|heic|heif|svg)$/i;
root.addEventListener(
  "drop",
  (event) => {
    const data = event.dataTransfer;
    if (!data || data.getData("text/html")) return;
    const images = Array.from(data.files ?? []).filter(
      (file) => file.type.startsWith("image/") || imageName.test(file.name),
    );
    if (!images.length) return;
    event.preventDefault();
    event.stopPropagation();
    if (documentContext)
      post({
        type: "editorWarning",
        code: "image-unsupported",
        source: "edit",
        ...documentContext,
      });
  },
  true,
);
const editor = await InkKitEditor.mount(
  root,
  {
    changed(snapshot) {
      const { format, documentId, generation } = snapshot;
      post({
        type: "changed",
        format,
        ...(snapshot.format === "rtf"
          ? { document: JSON.stringify(snapshot.document) }
          : { text: snapshot.text }),
        documentId,
        generation,
      });
    },
    commandStateChanged(state) {
      documentContext = {
        documentId: state.documentId,
        generation: state.generation,
      };
      post({ type: "commands", ...state });
    },
    openLink(href) {
      // Relative links and custom schemes are not for the system to open.
      if (canOpenLink(href)) post({ type: "openLink", href: href.trim() });
    },
    copy(text) {
      post({ type: "copy", text });
    },
    error(error) {
      const context = errorContexts.get(error) ?? documentContext;
      if (context)
        post({
          type: "editorWarning",
          code: error.code,
          source: error.code === "clipboard-unavailable" ? "clipboard" : "edit",
          message: error.message,
          reason: diagnosticReason(error),
          ...context,
        });
    },
    clipboard: writeClipboard,
  },
  { formats, textInput: { smartPunctuation: false }, files, wikiLinks },
);
finder = editor.findSession((state) => post({ type: "searchState", ...state }));
diagnosticsReader = () => editor.diagnosticReport();
function diagnosticReason(error: InkKitError): string | undefined {
  if (error.code !== "preservation") return undefined;
  const report = diagnosticsReader?.();
  const events = report?.events ?? [];
  for (let index = events.length - 1; index >= 0; index--) {
    const event = events[index];
    if (event && event.code === error.code && event.reason) return event.reason;
  }
  return undefined;
}

function guardedCommand<T>(
  action: () => T,
): T | { commandError: string; message: string; reason?: string } {
  try {
    return action();
  } catch (error) {
    // Any other rejection leaves the editor usable and the person's text untouched.
    if (
      error instanceof InkKitError &&
      error.code !== "destroyed" &&
      error.code !== "internal"
    )
      return {
        commandError: error.code,
        message: error.message,
        reason: diagnosticReason(error),
      };
    throw error;
  }
}

const facade = {
  setDiagnosticsEnabled: (enabled: boolean) =>
    editor.setDiagnosticsEnabled(enabled),
  diagnosticReport: () => editor.diagnosticReport(),
  clipboardResponse(requestId: string, response: { error?: string }) {
    const reply = clipboardReplies.get(requestId);
    clipboardReplies.delete(requestId);
    if (response.error) reply?.reject(new Error(response.error));
    else reply?.resolve();
  },
  load(
    source: string,
    nextGeneration: number,
    documentId = String(nextGeneration),
    format: HostFormat = "md",
  ) {
    editor.loadDocument(
      documentInput(source, nextGeneration, documentId, format),
    );
  },
  reload(
    source: string,
    nextGeneration: number,
    documentId = String(nextGeneration),
    format: HostFormat = "md",
  ) {
    editor.reloadDocument(
      documentInput(source, nextGeneration, documentId, format),
    );
  },
  snapshot(expectedGeneration: number) {
    try {
      return bridged(editor.snapshot(expectedGeneration));
    } catch (error) {
      if (error instanceof InkKitError)
        return {
          snapshotError: error.code,
          message: error.message,
          reason: diagnosticReason(error),
        };
      throw error;
    }
  },
  convert(format: HostFormat, expectedGeneration: number) {
    try {
      return bridgedConversion(
        editor.convertDocument(format, expectedGeneration),
      );
    } catch (error) {
      if (error instanceof InkKitError)
        return {
          snapshotError: error.code,
          message: error.message,
          reason: diagnosticReason(error),
        };
      throw error;
    }
  },
  async clipboard(expected: number) {
    const output = await editor.clipboardSnapshot("document", expected);
    warnIfDegraded(output);
    return output;
  },
  // Shows every wiki link and embed again, such as after a folder grant. A stale request changes nothing.
  refreshReferences(expected: number) {
    try {
      editor.refreshReferences(undefined, expected);
      return true;
    } catch (error) {
      if (error instanceof InkKitError) return false;
      throw error;
    }
  },
  setEditingMode: (mode: "source" | "formatted", expected: number) =>
    guardedCommand(() => editor.setEditingMode(mode, expected)),
  undo: (expected: number) => guardedCommand(() => editor.undo(expected)),
  redo: (expected: number) => guardedCommand(() => editor.redo(expected)),
  replace: (search: string, replacement: string, expected: number) =>
    guardedCommand(() => finder!.replace(search, replacement, expected)),
  replaceAll: (search: string, replacement: string, expected: number) =>
    guardedCommand(() => finder!.replaceAll(search, replacement, expected)),
  async printable(expectedGeneration: number) {
    try {
      const output = await editor.printableSnapshot(expectedGeneration);
      return {
        documentId: output.documentId,
        generation: output.generation,
        revision: output.revision,
        format: output.format,
        html: output.html,
        styles: output.styles,
        assetCount: output.assets.length,
        warnings: output.warnings,
      };
    } catch (error) {
      if (error instanceof InkKitError)
        return {
          snapshotError: error.code,
          message: error.message,
          reason: diagnosticReason(error),
        };
      throw error;
    }
  },
  format: (
    command: FormatCommand,
    options: FormatOptions | null,
    expected: number,
  ) =>
    guardedCommand(() =>
      editor.format(command, options ?? undefined, expected),
    ),
  linkContext: (expected: number) => {
    const snapshot = editor.textSnapshot(expected);
    const rect = editor.textRangesRects([snapshot.selection])[0]?.[0];
    return {
      rect: rect ?? null,
      href: editor.commandState(expected).caret.href ?? null,
    };
  },
  focus: editor.focus.bind(editor),
  find: (search: string, expected: number, direction = 0) =>
    guardedCommand(() =>
      finder!.find(
        search,
        direction ? { direction: direction < 0 ? "previous" : "next" } : {},
        expected,
      ),
    ),
  insertText: (text: string, expected: number) =>
    guardedCommand(() => editor.insertText(text, expected)),
  keyDown: (input: KeyInput, expected: number) =>
    guardedCommand(() => editor.keyDown(input, expected)),
  pasteAsPlainText: (text: string, expected: number) =>
    guardedCommand(() => editor.pasteAsPlainText(text, expected)),
  table: (command: TableCommand, expected: number) =>
    guardedCommand(() => editor.table(command, undefined, expected)),
  normalizeLink: (input: string) => normalizeLinkAddress(input) ?? null,
  setAccent: (color: string) =>
    document.documentElement.style.setProperty("--inkkit-accent-color", color),
  setTextSize: (px: number) =>
    document.documentElement.style.setProperty("font-size", `${px}px`),
  setReadingWidth: (width: number | null) => {
    if (width !== null && Number.isFinite(width) && width > 0)
      document.documentElement.style.setProperty(
        "--inkkit-reading-width",
        `${width}px`,
      );
    else
      document.documentElement.style.removeProperty("--inkkit-reading-width");
  },
  setKeymap: editor.setKeymap.bind(editor),
};
Object.assign(window, { editor: facade });
window.addEventListener("keydown", (event) => {
  if (
    event.metaKey &&
    !event.altKey &&
    !event.ctrlKey &&
    event.key.toLowerCase() === "k" &&
    editor.commandState().commands.format.link
  ) {
    event.preventDefault();
    post({ type: "requestLink" });
  }
});
window.addEventListener("error", (event) =>
  post({ type: "error", message: event.message }),
);
window.addEventListener("unhandledrejection", (event) =>
  post({ type: "error", message: String(event.reason) }),
);
post({ type: "ready" });
