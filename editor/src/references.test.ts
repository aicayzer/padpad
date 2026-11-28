import { beforeAll, beforeEach, describe, expect, it } from "vitest";

type Message = Record<string, any>;
type Facade = Record<string, any>;

const posted: Message[] = [];
const requests: Message[] = [];
let answer: (request: Message) => unknown = () => ({ kind: "missing" });
let facade: Facade;

// A one-pixel PNG.
const png =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";

async function settle(): Promise<void> {
  for (let index = 0; index < 5; index++)
    await new Promise((resolve) => setTimeout(resolve, 0));
}

function root(): HTMLElement {
  return document.getElementById("editor")!;
}

describe("images and wiki links", () => {
  beforeAll(async () => {
    document.body.innerHTML = '<div id="editor"></div>';
    Object.assign(window, {
      webkit: {
        messageHandlers: {
          host: { postMessage: (message: Message) => posted.push(message) },
          references: {
            postMessage: async (message: Message) => {
              requests.push(message);
              return answer(message);
            },
          },
        },
      },
    });
    await import("./main");
    facade = (window as unknown as { editor: Facade }).editor;
  });

  beforeEach(() => {
    requests.length = 0;
    posted.length = 0;
  });

  it("asks native code how to show path images and embeds, scoped to the document", async () => {
    answer = () => ({
      kind: "image",
      url: "padpad-image://image/photo",
      mimeType: "image/png",
      label: "Photo",
    });
    const source = "![Photo](photos/a%20b.png)\n\n![[diagram.png]]\n";
    facade.load(source, 1, "images");
    await settle();
    expect(requests).toContainEqual({
      action: "resolve",
      kind: "path",
      target: "photos/a%20b.png",
      label: "Photo",
      documentId: "images",
      generation: 1,
    });
    expect(requests).toContainEqual(
      expect.objectContaining({
        action: "resolve",
        kind: "wiki",
        target: "diagram.png",
        documentId: "images",
        generation: 1,
      }),
    );
    const image = root().querySelector("img");
    expect(image?.getAttribute("src")).toBe("padpad-image://image/photo");
    // Showing an image never changes the document.
    expect(facade.snapshot(1)).toMatchObject({ text: source, dirty: false });
  });

  it("shows a placeholder whose button asks native code for access", async () => {
    answer = () => ({
      kind: "file",
      appearance: "placeholder",
      symbol: "image",
      label: "Photo",
      action: "Allow Access…",
    });
    facade.load("![Photo](photo.png)\n", 2, "access");
    await settle();
    const button = Array.from(root().querySelectorAll("button")).find(
      (candidate) => candidate.textContent === "Allow Access…",
    );
    expect(button).toBeDefined();
    button!.click();
    expect(posted).toContainEqual({
      type: "allowFileAccess",
      kind: "path",
      target: "photo.png",
      label: "Photo",
      documentId: "access",
      generation: 2,
    });
    expect(facade.snapshot(2).dirty).toBe(false);
  });

  it("resolves again when asked, and ignores a stale request", async () => {
    answer = () => ({ kind: "missing", label: "Photo" });
    facade.load("![Photo](photo.png)\n", 3, "refresh");
    await settle();
    const before = requests.length;
    expect(facade.refreshReferences(3)).toBe(true);
    await settle();
    expect(requests.length).toBeGreaterThan(before);
    expect(facade.refreshReferences(2)).toBe(false);
  });

  it("copies an image with the bytes native code exports", async () => {
    answer = (request) =>
      request.action === "export"
        ? { bytes: png, mimeType: "image/png", filename: "photo.png" }
        : {
            kind: "image",
            url: "padpad-image://image/photo",
            mimeType: "image/png",
            label: "Photo",
          };
    facade.load("Before ![Photo](photo.png) after\n", 4, "copy");
    await settle();
    const output = await facade.clipboard(4);
    expect(requests).toContainEqual(
      expect.objectContaining({ action: "export", target: "photo.png" }),
    );
    expect(output.html).toContain("data:image/png;base64,");
    expect(output.html).not.toContain("padpad-image:");
    expect(posted.some((message) => message.type === "editorWarning")).toBe(
      false,
    );
  });

  it("copies a readable placeholder when native code has no bytes", async () => {
    answer = (request) => {
      if (request.action === "export") throw new Error("image-unavailable");
      return {
        kind: "image",
        url: "padpad-image://image/photo",
        mimeType: "image/png",
        label: "Photo",
      };
    };
    facade.load("![Photo](photo.png)\n", 5, "degraded");
    await settle();
    const output = await facade.clipboard(5);
    expect(output.html).not.toContain("padpad-image:");
    expect(posted).toContainEqual(
      expect.objectContaining({
        type: "editorWarning",
        code: "image-unavailable",
        source: "clipboard",
      }),
    );
  });

  it("opens a wiki link through native code with its target", async () => {
    facade.load("See [[Projects/Plan#Goals|the plan]].\n", 6, "wiki");
    await settle();
    const link = root().querySelector(".inkkit-wiki-link") as HTMLElement;
    expect(link?.textContent).toContain("the plan");
    link.dispatchEvent(
      new KeyboardEvent("keydown", {
        key: "Enter",
        bubbles: true,
        cancelable: true,
      }),
    );
    expect(posted).toContainEqual({
      type: "openWikiLink",
      target: "Projects/Plan",
      documentId: "wiki",
      generation: 6,
    });
    expect(facade.snapshot(6)).toMatchObject({
      text: "See [[Projects/Plan#Goals|the plan]].\n",
      dirty: false,
    });
  });

  it.each(["formatted", "source"])(
    "refuses a dropped image file in %s mode and leaves other drops alone",
    async (mode) => {
      const generation = mode === "source" ? 8 : 7;
      facade.load("Keep this", generation, "drop");
      if (mode === "source") facade.setEditingMode("source", generation);
      const surface = root().querySelector(
        mode === "source" ? "textarea" : '[contenteditable="true"]',
      ) as Element;
      const drop = (files: File[]) => {
        const event = new Event("drop", { bubbles: true, cancelable: true });
        Object.defineProperty(event, "dataTransfer", {
          value: { files, items: [], types: ["Files"], getData: () => "" },
        });
        surface.dispatchEvent(event);
        return event;
      };
      const photo = new File(["x"], "photo.heic", { type: "image/heic" });
      expect(drop([photo]).defaultPrevented).toBe(true);
      await settle();
      expect(facade.snapshot(generation).text).toBe("Keep this");
      expect(posted).toContainEqual(
        expect.objectContaining({
          type: "editorWarning",
          code: "image-unsupported",
          source: "edit",
          documentId: "drop",
          generation,
        }),
      );
      posted.length = 0;
      drop([new File(["x"], "notes.pdf", { type: "application/pdf" })]);
      await settle();
      expect(posted.some((message) => message.type === "editorWarning")).toBe(
        false,
      );
    },
  );
});
