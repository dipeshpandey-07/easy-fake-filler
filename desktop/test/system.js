// Test for "Allow on entire laptop".
// 1. On every system: the answers are requested and matched to the right fields (fake AI).
// 2. On Windows only: a real form is read and filled through uia.ps1.
"use strict";
const assert = require("assert");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawn, spawnSync } = require("child_process");
const { SystemFiller, getAnswers } = require("../src/system/fill");

const fakeAi = async (msg) => {
  if (msg.type === "ai-long") return { ok: true, text: "A long answer. " };
  const answers = {};
  for (const f of msg.fields) answers[f.id] = f.kind === "choice" ? f.options.find((o) => o === "Mercury") || f.options[0] : "Sam Rai";
  return { ok: true, answers };
};

async function logicTest() {
  const { answers } = await getAnswers("t", [
    { id: "7.1", kind: "text", question: "Name" },
    { id: "7.2", kind: "long", question: "About you" },
  ], fakeAi);
  assert.deepStrictEqual(answers, { "7.1": "Sam Rai", "7.2": "A long answer." });

  let runs = 0;
  const run = async () => { runs++; return { ok: true, window: null, fields: [] }; };
  const off = new SystemFiller({ getSettings: () => ({ systemWide: false }), run, supported: true });
  assert.strictEqual((await off.aiFill()).handled, false);
  assert.strictEqual(runs, 0, "nothing may be read while the option is off");
  const on = new SystemFiller({ getSettings: () => ({ systemWide: true, hotkey: "CapsLock" }), run, supported: true });
  assert.deepStrictEqual(await on.aiFill(), { handled: false, message: "" });
  console.log("logic ok");
}

async function windowsTest() {
  const script = path.join(__dirname, "..", "src", "system", "uia.ps1");
  const state = path.join(os.tmpdir(), "eff-state-" + process.pid + ".json");
  const form = spawn("powershell.exe", ["-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-File", path.join(__dirname, "system-form.ps1"), "-StateFile", state], { stdio: "inherit" });
  const read = () => { try { return JSON.parse(fs.readFileSync(state, "utf8").replace(/^\uFEFF/, "")); } catch (e) { return null; } };
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  try {
    for (let i = 0; i < 100 && !read(); i++) await wait(200);
    assert.ok(read(), "the test form did not open");
    const handle = String(read().handle);
    const uia = (mode, input) => {
      const r = spawnSync("powershell.exe", ["-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-File", script, "-Mode", mode, "-WindowHandle", handle],
        { input: input ? JSON.stringify(input) : "", encoding: "utf8", timeout: 90000 });
      console.log(mode, r.stdout, r.stderr);
      return JSON.parse(r.stdout);
    };
    const scan = uia("scan");
    assert.ok(scan.ok, scan.error);
    const questions = scan.fields.map((f) => f.question).join(" | ");
    assert.ok(/Full name/.test(questions), "name field missing");
    assert.ok(!/Password|City/.test(questions), "password or filled field must be skipped");
    const { answers } = await getAnswers(scan.window.title, scan.fields, fakeAi);
    const result = uia("apply", { window: scan.window, answers, delayMs: 0 });
    assert.ok(result.ok, result.error);
    await wait(1000);
    const after = read();
    assert.strictEqual(after.name, "Sam Rai");
    assert.strictEqual(after.city, "Keep me");
    assert.strictEqual(after.password, "");
    assert.strictEqual(after.mercury, true);
    console.log("windows form ok");
  } finally {
    form.kill();
  }
}

(async () => {
  await logicTest();
  if (process.platform === "win32") await windowsTest();
})().catch((e) => { console.error("TEST FAILED", e); process.exit(1); });
