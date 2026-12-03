// Rebuilds src/releases.json, the data behind /releases/, from the GitHub releases of the app.
// Each entry keeps the "What's new" part of the release notes; the install instructions and
// checksums that follow it stay on GitHub. Run after each release: npm run releases
// (GH_TOKEN is used if set).
import { writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const REPO = "crash2bash/bitspring";
const out = fileURLToPath(new URL("../src/releases.json", import.meta.url));

const headers = { Accept: "application/vnd.github+json", "User-Agent": "bitspring-site" };
if (process.env.GH_TOKEN) headers.Authorization = `Bearer ${process.env.GH_TOKEN}`;

const releases = [];
for (let page = 1; ; page++) {
  const res = await fetch(`https://api.github.com/repos/${REPO}/releases?per_page=100&page=${page}`, { headers });
  if (!res.ok) throw new Error(`GitHub answered ${res.status}: ${await res.text()}`);
  const batch = await res.json();
  releases.push(...batch);
  if (batch.length < 100) break;
}

// Where the "What's new" part ends: the update hint, the per-platform install notes, the
// checksums, or a repeat of an earlier release's notes ("From 0.6.0:").
const END = [
  /^(BitSpring|Hifi) (updates itself|0\.3\.0 (and later )?offers?)/,
  /^\*\*(Mac|Windows|Android|Linux|iPhone|SHA-256)\*\*/,
  /^The iPhone build/,
  /^\| File/,
  /^From \d+\.\d+\.\d+:/,
];

function notesOf(body) {
  const lines = body.replace(/\r\n/g, "\n").split("\n");
  const start = lines.findIndex((l) => /^\*\*What's (new|fixed)\*\*/.test(l.trim()));
  if (start < 0) {
    // The first release had no such section, only an opening sentence.
    const first = lines[0].replace(/\s*Built from \w+\.?\s*$/, "").trim();
    return first;
  }
  const kept = [];
  for (const line of lines.slice(start + 1)) {
    if (END.some((re) => re.test(line.trim()))) break;
    kept.push(line);
  }
  return kept.join("\n").trim();
}

// GitHub may carry forward identical installers to preserve its /latest/download links.
// Compare their digests to find the release that actually shipped each downloadable file.
const installers = {
  macFile: ["macOS", "BitSpring-mac.dmg"],
  windowsFile: ["Windows", "BitSpring-windows-setup.exe"],
  linuxFile: ["Linux", "BitSpring-linux.AppImage"],
  linuxDeb: ["Linux", "BitSpring-linux.deb"],
  android: ["Android", "BitSpring-android.apk"],
};
const downloads = {};
const digests = new Map();
const data = [];
let splitReleases = false;
for (const r of releases
  .filter((r) => !r.draft && !r.prerelease && /^v\d+\.\d+\.\d+$/.test(r.tag_name))
  .sort((a, b) => a.published_at.localeCompare(b.published_at))) {
  const version = r.tag_name.slice(1);
  if (version === "0.26.1") splitReleases = true;
  const platforms = new Set();
  for (const [key, [platform, file]] of Object.entries(installers)) {
    const asset = r.assets.find((a) => a.name === file);
    if (!asset) continue;
    if (asset.digest && asset.digest === digests.get(key)) continue;
    digests.set(key, asset.digest);
    downloads[key] = { version, url: asset.browser_download_url };
    platforms.add(platform);
  }
  data.push({
    version, name: r.name, date: r.published_at, url: r.html_url, notes: notesOf(r.body ?? ""),
    // Only label releases from the introduction of per-platform updates onward.
    ...(splitReleases && platforms.size ? { platforms: [...platforms] } : {}),
  });
}
for (const key of Object.keys(installers)) {
  if (!downloads[key]) throw new Error(`No published installer for ${key}`);
}
data.reverse();
writeFileSync(out, JSON.stringify(data, null, 2) + "\n");
writeFileSync(new URL("../src/downloads.json", import.meta.url), JSON.stringify(downloads, null, 2) + "\n");
console.log(`${data.length} releases, newest ${data[0]?.version} → src/releases.json, src/downloads.json`);
