import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

/** Where the `hs` command line tool may live, in order of preference. */
const HS_CANDIDATES = [
  "/opt/homebrew/bin/hs",
  "/usr/local/bin/hs",
  "/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs",
];

/** Shared with the Hammerspoon engine; it reads this on every call. */
const STATE_FILE = join(homedir(), ".hammerspoon", "display-focus-state.json");

export class HammerspoonUnavailableError extends Error {}
export class DisplayFocusError extends Error {}

export type Display = {
  index: number;
  /** Stable hardware UUID for the display. Used as the label key. */
  key: string;
  name: string;
  label: string;
  id: number;
  main: boolean;
  builtin: boolean;
  focused: boolean;
  width: number;
  height: number;
  x: number;
  y: number;
  topApp: string;
  topTitle: string;
};

export type DisplaysPayload = {
  accessibility: boolean;
  hammerspoon: string;
  displays: Display[];
};

function hsBinary(): string {
  const found = HS_CANDIDATES.find((candidate) => existsSync(candidate));
  if (!found) {
    throw new HammerspoonUnavailableError(
      'Could not find the `hs` command line tool. Install Hammerspoon, then run hs.ipc.cliInstall("/opt/homebrew").',
    );
  }
  return found;
}

/**
 * Evaluate a Lua expression inside the running Hammerspoon instance.
 *
 * `spawn` is used rather than `exec`/`execFile` for two reasons:
 *   - Lua source is passed as an argv entry, so no shell ever parses it.
 *   - stdin is set to "ignore" rather than a pipe. Given `-c`, `hs` still reads
 *     stdin when it is a pipe and blocks until killed, which makes execFile
 *     hang until its timeout on every single call.
 *
 * `hs` may print banner lines before the result, so the last non-empty line is
 * treated as the payload.
 */
async function runHs<T>(expression: string, timeoutMs = 5000): Promise<T> {
  const binary = hsBinary();

  const stdout = await new Promise<string>((resolve, reject) => {
    const child = spawn(binary, ["-c", `return ${expression}`], {
      stdio: ["ignore", "pipe", "pipe"],
    });

    let out = "";
    let err = "";
    let settled = false;

    const finish = (fn: () => void) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      fn();
    };

    const timer = setTimeout(() => {
      child.kill("SIGTERM");
      finish(() => reject(new DisplayFocusError(`Hammerspoon did not respond within ${timeoutMs}ms.`)));
    }, timeoutMs);

    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (chunk: string) => (out += chunk));
    child.stderr.on("data", (chunk: string) => (err += chunk));

    child.on("error", (error) => {
      finish(() => reject(new HammerspoonUnavailableError(`Could not run ${binary}: ${error.message}`)));
    });

    child.on("close", (code) => {
      finish(() => {
        if (code !== 0) {
          if (`${out}\n${err}`.includes("message port")) {
            reject(
              new HammerspoonUnavailableError(
                'Hammerspoon is not running, or `require("hs.ipc")` is missing from ~/.hammerspoon/init.lua.',
              ),
            );
            return;
          }
          reject(new DisplayFocusError(err.trim() || `hs exited with code ${code}.`));
          return;
        }
        resolve(out);
      });
    });
  });

  const payload = stdout
    .split("\n")
    .map((line) => line.trim())
    .filter(Boolean)
    .pop();

  if (payload === undefined) {
    throw new DisplayFocusError("Hammerspoon returned no output.");
  }

  try {
    return JSON.parse(payload) as T;
  } catch {
    throw new DisplayFocusError(`Unexpected response from Hammerspoon: ${payload}`);
  }
}

export async function listDisplays(): Promise<DisplaysPayload> {
  return runHs<DisplaysPayload>("listDisplaysJSON()");
}

/** Focus slot `index` and return the label of the display that was targeted. */
export async function focusDisplay(index: number): Promise<{ ok: boolean; label: string }> {
  return runHs<{ ok: boolean; label: string }>(`focusDisplayJSON(${index})`);
}

type StateFile = { labels?: Record<string, string> };

async function readState(): Promise<StateFile> {
  try {
    return JSON.parse(await readFile(STATE_FILE, "utf8")) as StateFile;
  } catch {
    // Missing or corrupt state is normal; start from empty.
    return {};
  }
}

/** Set (or clear, when `label` is blank) a display's custom label. */
export async function setLabel(key: string, label: string | null): Promise<void> {
  const state = await readState();
  const labels = { ...(state.labels ?? {}) };

  const trimmed = label?.trim();
  if (trimmed) {
    labels[key] = trimmed;
  } else {
    delete labels[key];
  }

  await mkdir(dirname(STATE_FILE), { recursive: true });
  await writeFile(STATE_FILE, `${JSON.stringify({ ...state, labels }, null, 2)}\n`, "utf8");
}
