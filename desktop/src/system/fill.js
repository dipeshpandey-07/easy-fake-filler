// "Allow on entire laptop": fills the form in whatever window is in front (any app or browser).
// Windows only. uia.ps1 reads and writes the fields; this file asks the AI for the answers.
"use strict";
const path = require("path");
const { spawn } = require("child_process");
const ai = require("../ai");

const SUPPORTED = process.platform === "win32";

// PowerShell cannot read inside the packaged app archive, so the script is unpacked next to it.
const SCRIPT = path.join(__dirname, "uia.ps1").replace("app.asar" + path.sep, "app.asar.unpacked" + path.sep);

function runUia(mode, input) {
  return new Promise((resolve, reject) => {
    const exe = path.join(process.env.SystemRoot || "C:\\Windows", "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
    const child = spawn(
      exe,
      ["-NoProfile", "-NonInteractive", "-STA", "-ExecutionPolicy", "Bypass", "-File", SCRIPT, "-Mode", mode, "-SkipProcessId", String(process.pid)],
      { windowsHide: true, timeout: 90 * 1000 }
    );
    const out = [];
    let errors = "";
    child.stdout.on("data", (d) => out.push(d));
    child.stderr.on("data", (d) => (errors += d));
    child.on("error", reject);
    child.on("close", () => {
      try {
        resolve(JSON.parse(Buffer.concat(out).toString("utf8")));
      } catch (e) {
        reject(new Error("Could not read the window. " + errors.trim().slice(0, 200)));
      }
    });
    child.stdin.on("error", () => {});
    child.stdin.end(input ? JSON.stringify(input) : "");
  });
}

// Asks the AI for every field. Returns { answers: {fieldId: value}, problems: [] }.
async function getAnswers(title, fields, handle = ai.handle) {
  const answers = {};
  const problems = [];
  // Short ids keep the AI's reply reliable; the real ids are mapped back afterwards.
  const numbered = fields.map((f, i) => ({ ...f, short: "f" + (i + 1) }));
  const shortFields = numbered.filter((f) => f.kind !== "long");
  if (shortFields.length) {
    const reply = await handle({
      type: "ai-short",
      pageTitle: title,
      fields: shortFields.map((f) => ({ id: f.short, kind: f.kind, question: f.question, ...(f.options ? { options: f.options } : {}) })),
    });
    if (!reply || !reply.ok) throw new Error((reply && reply.error) || "The AI did not answer.");
    for (const f of shortFields) {
      const value = reply.answers[f.short];
      if (value !== undefined && value !== null && value !== "") answers[f.id] = value;
    }
  }
  for (const f of numbered.filter((f) => f.kind === "long")) {
    const reply = await handle({ type: "ai-long", pageTitle: title, question: f.question.slice(0, 800) });
    if (reply && reply.ok) answers[f.id] = String(reply.text).trim();
    else problems.push((reply && reply.error) || "A long answer failed.");
  }
  return { answers, problems };
}

class SystemFiller {
  constructor({ getSettings, say, run = runUia, supported = SUPPORTED }) {
    this.getSettings = getSettings;
    this.say = say || (() => {});
    this.run = run;
    this.supported = supported;
    this.busy = false;
  }

  // Same result shape as Filler.aiFill: handled=false means "nothing to fill here, leave the key alone".
  async aiFill({ onClaimed } = {}) {
    const s = this.getSettings();
    if (!this.supported || !s.systemWide) return { handled: false };
    if (this.busy) return { handled: true, message: "Still working on the last fill. One moment." };
    this.busy = true;
    try {
      const scan = await this.run("scan");
      if (!scan.ok) return { handled: false, message: "I could not read this window: " + scan.error };
      if (!scan.window || !scan.fields.length) {
        // Silent for CapsLock, which people also press just to type capitals.
        return { handled: false, message: s.hotkey === "CapsLock" ? "" : "No empty form fields found in this window." };
      }
      if (onClaimed) onClaimed();
      if (!s.apiKey) return { handled: true, message: "No API key yet. Open Settings and paste your key." };
      if (s.popupStyle !== "none") this.say("Filling " + scan.fields.length + " empty fields. Stay in this window.");
      if (s.startDelaySec > 0) await new Promise((r) => setTimeout(r, s.startDelaySec * 1000));
      const { answers, problems } = await getAnswers(scan.window.title, scan.fields);
      const result = await this.run("apply", { window: scan.window, answers, delayMs: s.fieldDelayMs });
      if (!result.ok) return { handled: true, message: result.error };
      const summary = "AI answered " + result.filled + " of " + scan.fields.length + " fields." + (problems.length ? " " + problems[0] : "");
      const quiet = s.popupStyle === "none" && !problems.length && result.filled === scan.fields.length;
      return { handled: true, message: quiet ? "" : summary, report: { ok: true, filled: result.filled, total: scan.fields.length } };
    } catch (error) {
      return { handled: true, message: (error && error.message) || String(error) };
    } finally {
      this.busy = false;
    }
  }
}

module.exports = { SystemFiller, getAnswers, SUPPORTED };
