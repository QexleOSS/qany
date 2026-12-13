#!/usr/bin/env node
// Launcher: the real qany is a native binary downloaded into ./vendor on
// first run (no postinstall script). Forwards args and stdio.
//
// Overrides: QANY_REPO=owner/repo, QANY_VERSION=v0.1.0,
//             QANY_TARBALL=/path/to/local.tar.gz (offline/test use)

const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { spawnSync, execFileSync } = require("child_process");

const isWin = process.platform === "win32";
const BIN = path.join(__dirname, "vendor", isWin ? "qany.exe" : "qany");

function target() {
  const os = { linux: "linux-musl", darwin: "macos", win32: "windows" }[
    process.platform
  ];
  const arch = { x64: "x86_64", arm64: "aarch64" }[process.arch];
  if (!os || !arch) {
    throw new Error(
      `no prebuilt binary for ${process.platform}/${process.arch}. Build from source: zig build-exe -O ReleaseFast main.zig -femit-bin=qany`,
    );
  }
  return `${arch}-${os}`;
}

async function download(url, dest) {
  const res = await fetch(url, { redirect: "follow" });
  if (!res.ok) throw new Error(`GET ${url} -> ${res.status}`);
  fs.writeFileSync(dest, Buffer.from(await res.arrayBuffer()));
}

async function ensureBinary() {
  if (fs.existsSync(BIN)) return BIN;

  const repo = process.env.QANY_REPO || "QexleOSS/qany";
  let version =
    process.env.QANY_VERSION || `v${require("./package.json").version}`;
  if (!version.startsWith("v")) version = `v${version}`;
  const t = target();
  const asset = `qany-${version}-${t}.${isWin ? "zip" : "tar.gz"}`;

  const tmp = fs.mkdtempSync(path.join(require("os").tmpdir(), "qany-"));
  try {
    let file;
    if (process.env.QANY_TARBALL) {
      file = process.env.QANY_TARBALL;
    } else {
      const base = `https://github.com/${repo}/releases/download/${version}`;
      file = path.join(tmp, asset);
      await download(`${base}/${asset}`, file);
      // Best-effort checksum verification against the release checksums.txt.
      try {
        const sumsFile = path.join(tmp, "checksums.txt");
        await download(`${base}/checksums.txt`, sumsFile);
        const line = fs
          .readFileSync(sumsFile, "utf8")
          .split("\n")
          .find((l) => l.trimEnd().endsWith(` ${asset}`));
        if (line) {
          const expected = line.split(/\s+/)[0];
          const actual = crypto
            .createHash("sha256")
            .update(fs.readFileSync(file))
            .digest("hex");
          if (actual !== expected)
            throw new Error(`checksum mismatch for ${asset}, aborting`);
        }
      } catch (e) {
        if (/checksum mismatch/.test(e.message)) throw e;
      }
    }

    fs.mkdirSync(path.dirname(BIN), { recursive: true });
    // System tar extracts both .tar.gz and (on Windows/modern systems) .zip.
    execFileSync("tar", ["-xf", file, "-C", path.dirname(BIN)], {
      stdio: "inherit",
    });
    if (!isWin) fs.chmodSync(BIN, 0o755);
    return BIN;
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
}

(async () => {
  const bin = await ensureBinary();
  const r = spawnSync(bin, process.argv.slice(2), { stdio: "inherit" });
  if (r.error) {
    console.error(`qany: failed to run ${bin}: ${r.error.message}`);
    process.exit(1);
  }
  process.exit(r.status ?? 1);
})().catch((e) => {
  console.error(`qany: ${e.message}`);
  process.exit(1);
});
