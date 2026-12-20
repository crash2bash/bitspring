#!/usr/bin/env node
// Pushes BitSpring's App Store listing to App Store Connect through the API (scripts/asc.mjs):
// texts for every locale in store/app-store-locales/*.json, the English screenshots in
// store/screenshots/{iphone-6.9,mac}, categories, copyright and the version number, for the
// iPhone or the Mac version (each counts its own versions). Safe to run again: it updates what
// is there.
//
//   node scripts/appstore-listing.mjs --platform ios --version 0.25.3            texts + version number
//   node scripts/appstore-listing.mjs --platform mac --version 0.25.3 --shots    … and replace the screenshots
//   add --whats-new for an update (the first version can't have release notes)
//
// Screenshots go to en-US only; the App Store shows them for every other language too.
import { readFileSync, readdirSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { asc } from "./asc.mjs";

const APP_ID = "6841891518"; // BitSpring: Hi-Res Music Player
const SITE = "https://bitspring.app/";
const SUPPORT = "https://github.com/crash2bash/bitspring/issues";
const PRIVACY = "https://bitspring.app/privacy/";
const COPYRIGHT = "2026 Oleksandr Hurov";

const args = process.argv.slice(2);
const version = args[args.indexOf("--version") + 1];
const platform = { ios: "IOS", mac: "MAC_OS" }[args[args.indexOf("--platform") + 1]];
if (!args.includes("--version") || !version || !args.includes("--platform") || !platform)
  throw new Error("usage: appstore-listing.mjs --platform ios|mac --version X [--shots] [--whats-new]");
const withShots = args.includes("--shots");
const withWhatsNew = args.includes("--whats-new");

const store = new URL("../store/", import.meta.url).pathname;
const localeDir = `${store}app-store-locales/`;
const only = args.includes("--only") ? args[args.indexOf("--only") + 1].split(",") : null; // e.g. --only en-US,de-DE
const locales = Object.fromEntries(
  readdirSync(localeDir)
    .filter((f) => f.endsWith(".json") && (!only || only.includes(f.slice(0, -5))))
    .map((f) => [f.slice(0, -5), JSON.parse(readFileSync(localeDir + f, "utf8"))]),
);

const LIMITS = { name: 30, subtitle: 30, promo_mac: 170, promo_iphone: 170, keywords_mac: 100, keywords_iphone: 100, description_mac: 4000, description_iphone: 4000 };
for (const [loc, t] of Object.entries(locales))
  for (const [k, max] of Object.entries(LIMITS))
    if ([...(t[k] ?? "")].length > max) throw new Error(`${loc}.${k} is ${[...t[k]].length} characters, the limit is ${max}`);

const all = async (path) => {
  const out = [];
  for (let next = path; next; ) {
    const r = await asc("GET", next);
    out.push(...r.data);
    next = r.links?.next;
  }
  return out;
};
const upsert = async (existing, type, attributes, relationships) =>
  existing
    ? asc("PATCH", `/v1/${type}/${existing.id}`, { data: { type, id: existing.id, attributes } })
    : asc("POST", `/v1/${type}`, { data: { type, attributes, relationships } });

// App-level information: categories, and name/subtitle/privacy link per locale.
// (Only one being prepared takes changes: with the app live and nothing of this to change there is
// none, and the live one answers 409.)
const EDITABLE = ["PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED"];
const appInfo = (await all(`/v1/apps/${APP_ID}/appInfos`)).find((i) => EDITABLE.includes(i.attributes.appStoreState));
if (appInfo) {
  await asc("PATCH", `/v1/appInfos/${appInfo.id}`, {
    data: {
      type: "appInfos",
      id: appInfo.id,
      relationships: {
        primaryCategory: { data: { type: "appCategories", id: "MUSIC" } },
        secondaryCategory: { data: { type: "appCategories", id: "UTILITIES" } },
      },
    },
  });
  await asc("PATCH", `/v1/apps/${APP_ID}`, {
    data: { type: "apps", id: APP_ID, attributes: { contentRightsDeclaration: "DOES_NOT_USE_THIRD_PARTY_CONTENT" } },
  });
  const infoLocs = await all(`/v1/appInfos/${appInfo.id}/appInfoLocalizations`);
  for (const [loc, t] of Object.entries(locales)) {
    const have = infoLocs.find((l) => l.attributes.locale === loc);
    await upsert(have, "appInfoLocalizations", { ...(have ? {} : { locale: loc }), name: t.name, subtitle: t.subtitle, privacyPolicyUrl: PRIVACY }, {
      appInfo: { data: { type: "appInfos", id: appInfo.id } },
    });
    console.log(`app info ${loc}: ${t.name} / ${t.subtitle}`);
  }
} else console.log("app info: none being prepared, left as it is");

// The platform's version being prepared: its number, copyright, and texts per locale.
const versions = (await all(`/v1/apps/${APP_ID}/appStoreVersions`)).filter(
  (v) =>
    v.attributes.platform === platform &&
    EDITABLE.includes(v.attributes.appStoreState),
);
if (!versions.length) throw new Error(`no ${platform} version is being prepared: make one first`);
for (const v of versions) {
  const mac = v.attributes.platform === "MAC_OS";
  await asc("PATCH", `/v1/appStoreVersions/${v.id}`, {
    data: { type: "appStoreVersions", id: v.id, attributes: { versionString: version, copyright: COPYRIGHT } },
  });
  const vLocs = await all(`/v1/appStoreVersions/${v.id}/appStoreVersionLocalizations`);
  for (const [loc, t] of Object.entries(locales)) {
    const attributes = {
      description: mac ? t.description_mac : t.description_iphone,
      keywords: mac ? t.keywords_mac : t.keywords_iphone,
      promotionalText: mac ? t.promo_mac : t.promo_iphone,
      marketingUrl: SITE,
      supportUrl: SUPPORT,
      ...(withWhatsNew ? { whatsNew: t.whats_new } : {}),
    };
    const have = vLocs.find((l) => l.attributes.locale === loc);
    await upsert(have, "appStoreVersionLocalizations", have ? attributes : { ...attributes, locale: loc }, {
      appStoreVersion: { data: { type: "appStoreVersions", id: v.id } },
    });
    console.log(`${v.attributes.platform} ${version} ${loc}`);
  }

  if (!withShots) continue;
  const en = (await all(`/v1/appStoreVersions/${v.id}/appStoreVersionLocalizations`)).find((l) => l.attributes.locale === "en-US");
  const displayType = mac ? "APP_DESKTOP" : "APP_IPHONE_67";
  const dir = `${store}screenshots/${mac ? "mac" : "iphone-6.9"}/`;
  const sets = await all(`/v1/appStoreVersionLocalizations/${en.id}/appScreenshotSets`);
  let set = sets.find((s) => s.attributes.screenshotDisplayType === displayType);
  if (set) for (const old of await all(`/v1/appScreenshotSets/${set.id}/appScreenshots`)) await asc("DELETE", `/v1/appScreenshots/${old.id}`);
  else
    set = (
      await asc("POST", "/v1/appScreenshotSets", {
        data: {
          type: "appScreenshotSets",
          attributes: { screenshotDisplayType: displayType },
          relationships: { appStoreVersionLocalization: { data: { type: "appStoreVersionLocalizations", id: en.id } } },
        },
      })
    ).data;
  for (const file of readdirSync(dir).filter((f) => f.endsWith(".png")).sort()) {
    const bytes = readFileSync(dir + file);
    const shot = (
      await asc("POST", "/v1/appScreenshots", {
        data: {
          type: "appScreenshots",
          attributes: { fileName: file, fileSize: statSync(dir + file).size },
          relationships: { appScreenshotSet: { data: { type: "appScreenshotSets", id: set.id } } },
        },
      })
    ).data;
    for (const op of shot.attributes.uploadOperations) {
      const res = await fetch(op.url, {
        method: op.method,
        headers: Object.fromEntries(op.requestHeaders.map((h) => [h.name, h.value])),
        body: bytes.subarray(op.offset, op.offset + op.length),
      });
      if (!res.ok) throw new Error(`upload of ${file} failed: ${res.status}`);
    }
    await asc("PATCH", `/v1/appScreenshots/${shot.id}`, {
      data: { type: "appScreenshots", id: shot.id, attributes: { uploaded: true, sourceFileChecksum: createHash("md5").update(bytes).digest("hex") } },
    });
    console.log(`${displayType} ${file}`);
  }
}
