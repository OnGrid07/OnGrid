// Local Watch: watches EVE's Local member list (and the site's wave panel) on the screen and sends alerts to the phone.
// It is a PowerShell program in localwatch/ with its own window, because reading text off the screen uses Windows' own
// text recognition. It only looks at the screen: it never touches the game client or sends it clicks or keys.
// The app writes "show" or "close" to it; it answers "watching" or "stopped", "hostile {names, colors}" when new
// hostiles come into Local, and "clear" when you accept everyone there. If the app goes away, it closes itself.
const { spawn } = require("child_process");
const path = require("path");

module.exports = ({ dataDir, changed, failed, hostile, clear }) => {
  // PowerShell can't read inside app.asar, so these files are unpacked next to it (asarUnpack in package.json)
  const script = path.join(__dirname, "localwatch", "LocalWatch.ps1").replace("app.asar" + path.sep, "app.asar.unpacked" + path.sep);
  const exe = path.join(process.env.SystemRoot || "C:\\Windows", "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
  let child = null, watching = false;
  const tell = word => { try { child.stdin.write(word + "\n"); } catch {} };
  function open() {
    if (child) { tell("show"); return; }
    const c = child = spawn(exe, ["-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-File", script, "-Hosted", "-DataDir", dataDir], { windowsHide: true, stdio: ["pipe", "pipe", "ignore"] });
    let rest = "", over = false;
    c.stdin.on("error", () => {}); // it closed while we were writing
    c.stdout.setEncoding("utf8");
    c.stdout.on("data", d => {
      const lines = (rest + d).split(/\r?\n/); rest = lines.pop();
      for (const l of lines) {
        if (l === "watching" || l === "stopped") { watching = l === "watching"; changed(); }
        else if (l === "clear") clear?.(); // "Everyone here is OK"
        else if (l.startsWith("hostile ")) { // new grey, orange, yellow or red pilots in Local
          let d = null; try { d = JSON.parse(l.slice(8)); } catch {}
          const list = v => Array.isArray(v) ? v : v == null ? [] : [v]; // older PowerShell writes a list of one as a plain value
          if (d && d.names != null) hostile?.({ names: list(d.names).map(String).slice(0, 50), colors: list(d.colors).map(String).slice(0, 50) });
        }
      }
    });
    const end = code => { if (over) return; over = true; if (child === c) { child = null; watching = false; } changed(); if (code) failed(); };
    c.on("error", () => end(1)); c.on("exit", end);
    changed();
  }
  return { open, close: () => { if (child) tell("close"); }, isOpen: () => !!child, isWatching: () => watching };
};