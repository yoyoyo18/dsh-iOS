/**
 * dsh-host-bridge-plus — DSHIOS-Plus tools that reach the app through the
 * host bridge, complementing dsh-host-bridge.
 *
 * Same contract as the upstream plugin: the app runs an HTTP listener on
 * loopback and hands this plugin its URL and token through the environment of
 * `dsh-serve`. Each capability there is one route here and one tool for the
 * agent. Without the environment (running the same image outside the app, e.g.
 * in the CLI emulator during tests) the plugin loads and registers nothing, so
 * the image stays usable everywhere.
 *
 * @module dsh-host-bridge-plus
 */
import { defineTool } from "@deepseek-ai/dsh-tools";
import { execFile as execFileCb } from "node:child_process";
import { promisify } from "node:util";

const execFile = promisify(execFileCb);

export const name = "host-bridge-plus";
export const inject = ["tools"];

const BASE = process.env.DSH_HOST_BRIDGE_URL;
const TOKEN = process.env.DSH_HOST_BRIDGE_TOKEN;
const configuredTimeout = Number(process.env.DSH_HOST_BRIDGE_TIMEOUT_MS ?? 20000);
const TIMEOUT_MS = Number.isFinite(configuredTimeout) && configuredTimeout >= 1000
  ? Math.min(configuredTimeout, 60000)
  : 20000;

/** Calls one bridge route and turns its error envelope into a thrown Error. */
async function call(path, { method = "GET", body } = {}) {
  if (!BASE || !TOKEN) throw new Error("the host bridge is not available in this environment");
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), TIMEOUT_MS);
  let response;
  try {
    response = await fetch(`${BASE}${path}`, {
      method,
      headers: {
        authorization: `Bearer ${TOKEN}`,
        ...(body ? { "content-type": "application/json" } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
      signal: controller.signal,
    });
  } catch (error) {
    if (error?.name === "AbortError") throw new Error(`the app did not answer within ${TIMEOUT_MS / 1000}s (it may be in the background)`);
    throw new Error(`could not reach the DSH app: ${error?.message ?? error}`);
  } finally {
    clearTimeout(timer);
  }
  const text = await response.text();
  let payload;
  try {
    payload = text ? JSON.parse(text) : {};
  } catch {
    throw new Error(`the app returned a non-JSON response (${response.status})`);
  }
  if (!response.ok) {
    const { code = "internal", message = `HTTP ${response.status}` } = payload.error ?? {};
    throw new Error(`${message} [${code}]`);
  }
  return payload;
}

export function apply(ctx) {
  // editor_setup never touches the host bridge: it works on the guest image
  // itself, so it registers even when the app is not listening (CLI emulator,
  // tests). Everything below needs the bridge, and registers only when the
  // app handed us its URL and token.
  ctx.tools.register(defineTool({
    name: "editor_setup",
    description:
      "Set up text editors inside the DSH Linux guest: micro, vim and nano install straight from apk. " +
      "Asking for code-server answers honestly instead of installing anything: VS Code's server ships 64-bit " +
      "binaries only, and this guest is iSH's emulated 32-bit x86, so real VS Code cannot run here — " +
      "move files with file_export and edit them in desktop VS Code instead.",
    parameters: {
      editor: {
        type: "string",
        enum: ["auto", "micro", "vim", "nano", "code-server"],
        description: "Which editor to set up. auto installs micro, vim and nano; anything else installs just that one.",
      },
    },
    output: {
      schema: {
        type: "object",
        additionalProperties: false,
        properties: {
          installed: { type: "array", items: { type: "string" } },
          failed: { type: "array", items: { type: "string" } },
          arch: { type: "string", description: "What uname -m reports for this guest." },
          notes: { type: "array", items: { type: "string" }, description: "Anything the result needs explained, e.g. the code-server verdict." },
        },
      },
      render: (_args, value) => {
        const lines = [];
        if (value.installed.length) lines.push(`Installed: ${value.installed.join(", ")}.`);
        if (value.failed.length) lines.push(`Failed: ${value.failed.join(", ")}.`);
        if (!value.installed.length && !value.failed.length) lines.push("Nothing was requested or nothing could be installed.");
        for (const note of value.notes ?? []) lines.push(note);
        return [{ type: "text", text: lines.join("\n") }];
      },
    },
    execute: async ({ editor }) => {
      const wanted = !editor || editor === "auto" ? ["micro", "vim", "nano"] : [editor];
      const arch = await execFile("uname", ["-m"]).then((r) => r.stdout.trim()).catch(() => "unknown");
      const arch64 = /aarch64|arm64|x86_64|amd64/i.test(arch);
      const installed = [];
      const failed = [];
      const notes = [];
      for (const name of wanted) {
        if (name === "code-server") {
          // Honest verdict first, then an attempt only when the arch could
          // actually run it — a multi-minute npm install that must fail is
          // worse than a clear answer now.
          if (!arch64) {
            failed.push(name);
            notes.push(
              `code-server ships 64-bit binaries only, and this guest reports ${arch} (iSH emulates 32-bit x86), so VS Code cannot run inside DSH. ` +
              "micro and vim are the in-guest editors; move files with file_export / file_import and edit them in desktop VS Code.",
            );
            continue;
          }
          try {
            await execFile("apk", ["add", "--no-progress", name]);
            installed.push(name);
          } catch (error) {
            failed.push(name);
            notes.push(`${name}: ${String(error?.message ?? error).slice(0, 200)}`);
          }
          continue;
        }
        try {
          await execFile("apk", ["add", "--no-progress", name]);
          installed.push(name);
        } catch (error) {
          failed.push(name);
          notes.push(`${name}: ${String(error?.message ?? error).slice(0, 160)}`);
        }
      }
      return { installed, failed, arch, notes };
    },
    presentCall: (args) => ({
      card: "generic",
      title: `Set up ${args.editor && args.editor !== "auto" ? args.editor : "editors (micro, vim, nano)"} in the guest`,
      kind: "other",
    }),
  }));

  if (!BASE || !TOKEN) {
    // Same image runs outside the app (CLI emulator, tests): register nothing else.
    return;
  }

  ctx.tools.register(defineTool({
    name: "tts_speak",
    description:
      "Read text out loud through the device's speaker, so the user hears it when they are not looking at the screen — " +
      "a recipe step while cooking, a summary on a walk, a 'done' spoken while the phone charges across the room. " +
      "Keep spoken text short and conversational: no code blocks, no tables, no markdown. " +
      "If DSH is already speaking, the call fails unless you pass interrupt: true to replace the current speech. " +
      "The app must be in the foreground for audio to play.",
    parameters: {
      text: { type: "string", description: "What to say. Required, at most 4000 characters, plain sentences rather than markup." },
      language: { type: "string", description: "Optional BCP-47 voice language, e.g. en-US or zh-CN. Defaults to the device's voice." },
      rate: { type: "number", description: "Speaking speed, 0.1 (slow) to 1.0 (fast). Default 0.5." },
      interrupt: { type: "boolean", description: "Replace speech already in progress. Default false." },
    },
    output: {
      schema: {
        type: "object",
        additionalProperties: false,
        properties: {
          spoken: { type: "boolean" },
          completed: { type: "boolean", description: "Whether the text finished playing (it can be interrupted or cut off)." },
          language: { type: "string" },
          note: { type: "string", description: "Present when the speech did not finish normally." },
        },
      },
      render: (_args, value) => [{
        type: "text",
        text: value.completed
          ? `Spoke the text aloud in ${value.language || "the device voice"}.`
          : `Started speaking (${value.note ?? "did not finish"}).`,
      }],
    },
    execute: ({ text, language, rate, interrupt }) => {
      if (!text) throw new Error("text is required — the sentence to say out loud");
      const body = { text };
      if (language !== undefined) body.language = language;
      if (rate !== undefined) body.rate = rate;
      if (interrupt !== undefined) body.interrupt = interrupt;
      return call("/v1/tts", { method: "POST", body });
    },
    presentCall: (args) => ({
      card: "generic",
      title: `Say it out loud: “${String(args.text ?? "").slice(0, 60)}”`,
      kind: "other",
    }),
  }));

  ctx.tools.register(defineTool({
    name: "haptic",
    description:
      "Play a haptic on the device, so the user feels a signal even when the phone is face down, in a pocket or locked. " +
      "Styles: impact (a tap, with an intensity you pick), notification (success, warning or error), selection (a light tick). " +
      "Use it sparingly and only for things worth feeling: a long task finished, an input you need now. Never in a loop.",
    parameters: {
      style: { type: "string", enum: ["impact", "notification", "selection"], description: "Which haptic to play. Required." },
      type: { type: "string", enum: ["success", "warning", "error"], description: "For style notification only. Default success." },
      intensity: { type: "number", description: "For style impact only, 0.1 to 1.0. Default 1.0." },
    },
    output: {
      schema: {
        type: "object",
        additionalProperties: false,
        properties: {
          played: { type: "boolean" },
          style: { type: "string" },
        },
      },
      render: (_args, value) => [{ type: "text", text: `Played a ${value.style} haptic.` }],
    },
    execute: ({ style, type, intensity }) => {
      if (!style) throw new Error("style is required: impact, notification or selection");
      const body = { style };
      if (type !== undefined) body.type = type;
      if (intensity !== undefined) body.intensity = intensity;
      return call("/v1/haptic", { method: "POST", body });
    },
    presentCall: () => ({ card: "generic", title: "Play a haptic", kind: "other" }),
  }));

  ctx.tools.register(defineTool({
    name: "device_time",
    description:
      "Read the device's current time: ISO 8601 with the local UTC offset, epoch seconds, the time zone name, wall-clock " +
      "local time and date, calendar identifier and system uptime. Check it before anything time-sensitive — " +
      "scheduling, deadlines, 'what time is it', or when the guest clock looks wrong.",
    parameters: {},
    output: {
      schema: {
        type: "object",
        additionalProperties: false,
        properties: {
          iso: { type: "string", description: "ISO 8601, including the local UTC offset." },
          epochSeconds: { type: "number" },
          timeZone: { type: "string", description: "IANA name, e.g. Asia/Shanghai." },
          utcOffsetSeconds: { type: "number" },
          localTime: { type: "string", description: "How the user would say the time, e.g. 14:05." },
          localDate: { type: "string" },
          calendarIdentifier: { type: "string" },
          firstWeekday: { type: "number" },
          uptimeSeconds: { type: "number" },
        },
      },
      render: (_args, value) => [{
        type: "text",
        text: `${value.iso} (${value.timeZone}, UTC${value.utcOffsetSeconds >= 0 ? "+" : ""}${Math.round(value.utcOffsetSeconds / 60)}m)\nLocal: ${value.localDate} ${value.localTime}`,
      }],
    },
    execute: () => call("/v1/time"),
    presentCall: () => ({ card: "generic", title: "Read the device clock", kind: "other" }),
  }));

  ctx.tools.register(defineTool({
    name: "download_file",
    description:
      "Fetch a file over http(s) through the DSH app's network stack and get its bytes back base64-encoded. " +
      "Write them into the workspace yourself (Buffer.from(base64, 'base64')) before working on the file. " +
      "At most 8 MB per call. Use url_fetch instead when you need the status code or headers of a page or API, " +
      "and plain curl when the guest network reaches the host fine.",
    parameters: {
      url: { type: "string", description: "Absolute http or https address of the file. Required." },
      name: { type: "string", description: "Name to report for the file. Defaults to the URL's last path segment or Content-Disposition." },
    },
    output: {
      schema: {
        type: "object",
        additionalProperties: false,
        properties: {
          name: { type: "string" },
          bytes: { type: "number" },
          base64: { type: "string" },
          contentType: { type: "string" },
        },
      },
      render: (_args, value) => [{
        type: "text",
        text: `Fetched “${value.name}” (${value.bytes} bytes, ${value.contentType || "unknown type"}). The base64 field carries the contents.`,
      }],
    },
    execute: ({ url, name }) => {
      if (!url) throw new Error("url is required: the absolute http or https address of the file");
      const body = { url };
      if (name !== undefined) body.name = name;
      return call("/v1/download", { method: "POST", body });
    },
    presentCall: (args) => ({ card: "generic", title: `Download ${args.url ?? "a file"}`, kind: "other" }),
  }));

  ctx.tools.register(defineTool({
    name: "url_fetch",
    description:
      "Fetch a URL through the DSH app's network stack and read the raw response: HTTP status, final URL after " +
      "redirects, content type, and the body base64-encoded (at most 4 MB). " +
      "Use it when the guest's network cannot reach the host, when you need the exact status and headers, " +
      "or when a page needs the app's TLS stack. Decode with Buffer.from(base64, 'base64') before parsing.",
    parameters: {
      url: { type: "string", description: "Absolute http or https address. Required." },
    },
    output: {
      schema: {
        type: "object",
        additionalProperties: false,
        properties: {
          status: { type: "number", description: "HTTP status code of the final response." },
          finalURL: { type: "string", description: "The address after following redirects." },
          contentType: { type: "string" },
          bytes: { type: "number" },
          base64: { type: "string" },
        },
      },
      render: (_args, value) => [{
        type: "text",
        text: `${value.status} ${value.finalURL} (${value.bytes} bytes, ${value.contentType || "unknown type"}). The base64 field carries the body.`,
      }],
    },
    execute: ({ url }) => {
      if (!url) throw new Error("url is required: the absolute http or https address to fetch");
      return call(`/v1/url/fetch?url=${encodeURIComponent(url)}`);
    },
    presentCall: (args) => ({ card: "generic", title: `Fetch ${args.url ?? "a URL"}`, kind: "other" }),
  }));

  ctx.tools.register(defineTool({
    name: "mail_compose",
    description:
      "Open Mail on the device with an email draft you prepared. The user confirms first, reads the draft, edits it " +
      "and sends it themselves — DSH never sends anything, and whether they sent it is not reported back. " +
      "Write a complete draft: real recipients, a subject line, and a body that stands on its own.",
    parameters: {
      to: { type: ["string", "array"], description: "One email address or a list of them. Required." },
      subject: { type: "string", description: "Subject line. At most 500 characters." },
      body: { type: "string", description: "The message. At most 50000 characters; isHTML decides how it is read." },
      isHTML: { type: "boolean", description: "Set true only when body really is HTML. Default false." },
    },
    output: {
      schema: {
        type: "object",
        additionalProperties: false,
        properties: {
          presented: { type: "boolean" },
          note: { type: "string" },
        },
      },
      render: (_args, value) => [{ type: "text", text: value.note }],
    },
    execute: (args) => {
      if (!args.to) throw new Error("to is required: an email address or a list of them");
      return call("/v1/mail", { method: "POST", body: args });
    },
    presentCall: (args) => ({
      card: "generic",
      title: `Draft an email to ${Array.isArray(args.to) ? args.to.join(", ") : args.to}`,
      kind: "other",
    }),
  }));

  ctx.tools.register(defineTool({
    name: "clipboard",
    description:
      "Read or write the device's clipboard. Writing puts a string where any other app can paste it — a link, a " +
      "generated key, a paragraph. Reading brings in whatever the user last copied, so they can hand DSH text " +
      "without a file picker. iOS itself may show its paste confirmation before a read is delivered; if it was " +
      "declined, ask the user to copy again instead of retrying in a loop.",
    parameters: {
      action: { type: "string", enum: ["read", "write"], description: "Whether to read the clipboard or write to it. Required." },
      text: { type: "string", description: "For write: the text to place on the clipboard. At most 1 MB." },
    },
    output: {
      schema: {
        type: "object",
        additionalProperties: false,
        properties: {
          hasText: { type: "boolean", description: "Read: whether the clipboard held text." },
          text: { type: "string", description: "Read: the clipboard contents." },
          written: { type: "boolean", description: "Write: whether the text was placed." },
          characters: { type: "number", description: "Write: how many characters were written." },
          note: { type: "string" },
        },
      },
      render: (_args, value) => {
        if (value.written) return [{ type: "text", text: `Placed ${value.characters} characters on the clipboard.` }];
        if (value.hasText) return [{ type: "text", text: `Clipboard (${value.text.length} characters):\n${value.text}` }];
        return [{ type: "text", text: value.note ?? "The clipboard holds no text right now." }];
      },
    },
    execute: ({ action, text }) => {
      if (!action) throw new Error("action is required: read or write");
      if (action === "write" && !text) throw new Error("text is required when writing to the clipboard");
      const body = { action };
      if (text !== undefined) body.text = text;
      return call("/v1/clipboard", { method: "POST", body });
    },
    presentCall: (args) => ({
      card: "generic",
      title: args.action === "read" ? "Read the clipboard" : "Write to the clipboard",
      kind: "other",
    }),
  }));

  ctx.tools.register(defineTool({
    name: "open_url",
    description:
      "Open a link on the device: Safari for web pages, Mail for mailto addresses. Only http, https and mailto are " +
      "allowed — everything else is refused by design, and iOS may refuse an open with no handler around. " +
      "Opening a link leaves DSH to the background; say what you opened and let the user come back when ready.",
    parameters: {
      url: { type: "string", description: "Absolute http, https or mailto address. Required." },
    },
    output: {
      schema: {
        type: "object",
        additionalProperties: false,
        properties: {
          opened: { type: "boolean" },
          url: { type: "string" },
        },
      },
      render: (_args, value) => [{ type: "text", text: `Opened ${value.url}.` }],
    },
    execute: ({ url }) => {
      if (!url) throw new Error("url is required: an absolute http, https or mailto address");
      return call("/v1/open", { method: "POST", body: { url } });
    },
    presentCall: (args) => ({ card: "generic", title: `Open ${args.url ?? "a link"}`, kind: "other" }),
  }));
}
