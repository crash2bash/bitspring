#!/usr/bin/env node
// Puts images and the preview video on the iPhone or Mac version's en-US product page through App Store
// Connect's asset library (appAssetLibraryImages/Videos + appAssetLibraryPlacements, API 4.6): the
// iPhone Duo and Mac screenshots, the product page header, the search results picture and the app
// previews. The older appScreenshotSets have no Duo type and no header or search picture at all.
//
//   node scripts/appstore-assets.mjs duo       store/screenshots/iphone-duo/*.png → IPHONE_DUO_PROFILE
//   node scripts/appstore-assets.mjs header    store/creative/header.png (3840×1646, 21:9)
//   node scripts/appstore-assets.mjs search    store/creative/search.png (3:2, 1920×1280 to 3840×2560)
//   node scripts/appstore-assets.mjs preview   store/previews/iphone-6.9.mp4 (886×1920, 15–30 s, with sound)
//   node scripts/appstore-assets.mjs mac --mac          store/screenshots/mac/*.png (2880×1800) → MAC_PROFILE
//   node scripts/appstore-assets.mjs header --mac       the same header and search pictures on the Mac's page
//   node scripts/appstore-assets.mjs preview --mac      store/previews/mac.mp4 (1920×1080, 15–30 s, with sound)
//   --mac picks the Mac version instead of the iPhone's; add --version X to pick the version
//   (default: the one that isn't live yet)
//
// Each run replaces what that slot had on the version. Placements can only change while the
// version is editable (PREPARE_FOR_SUBMISSION, or rejected); Apple refuses them in review.
import { readFileSync, readdirSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { basename } from "node:path";
import { asc } from "./asc.mjs";

const APP_ID = "6841891518"; // the asset library's id is the app's
const store = new URL("../store/", import.meta.url).pathname;
const SLOTS = {
  duo: { placementType: "APP_SCREENSHOT", placementGroup: "IPHONE_DUO_PROFILE", category: "APP_SCREENSHOTS_AND_PREVIEWS", dir: `${store}screenshots/iphone-duo/` },
  header: { placementType: "PRODUCT_PAGE_HEADER_ASSET", placementGroup: "DEFAULT_PROFILE", category: "CREATIVE_ASSETS", file: `${store}creative/header.png` },
  search: { placementType: "APP_STORE_SEARCH_RESULTS_ASSET", placementGroup: "DEFAULT_PROFILE", category: "CREATIVE_ASSETS", file: `${store}creative/search.png` },
  // The poster frame: the Signal face, five seconds in.
  preview: { placementType: "APP_PREVIEW", placementGroup: "IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE", category: "APP_SCREENSHOTS_AND_PREVIEWS", file: `${store}previews/iphone-6.9.mp4`, video: true, posterFrame: "00:00:05:00" },
};
const args = process.argv.slice(2);
const mac = args.includes("--mac");
if (mac) {
  SLOTS.mac = { placementType: "APP_SCREENSHOT", placementGroup: "MAC_PROFILE", category: "APP_SCREENSHOTS_AND_PREVIEWS", dir: `${store}screenshots/mac/` };
  // The Mac's poster frame: the Signal face, two seconds in (at five the first dissolve is under way).
  SLOTS.preview = { ...SLOTS.preview, placementGroup: "MAC_PROFILE", file: `${store}previews/mac.mp4`, posterFrame: "00:00:02:00" };
  delete SLOTS.duo;
}
const platform = mac ? { api: "MAC_OS", name: "Mac" } : { api: "IOS", name: "iPhone" };
const slot = SLOTS[args[0]];
if (!slot) throw new Error(`usage: appstore-assets.mjs ${Object.keys(SLOTS).join("|")} [--mac] [--version X]`);
const kind = slot.video
  ? { type: "appAssetLibraryVideos", collection: "videos", relationship: "video" }
  : { type: "appAssetLibraryImages", collection: "images", relationship: "image" };
const wanted = args.includes("--version") ? args[args.indexOf("--version") + 1] : null;

const all = async (path) => {
  const out = [];
  for (let next = path; next; ) {
    const r = await asc("GET", next);
    out.push(...r.data);
    next = r.links?.next;
  }
  return out;
};

const versions = (await all(`/v1/apps/${APP_ID}/appStoreVersions?filter[platform]=${platform.api}`)).filter((v) =>
  wanted ? v.attributes.versionString === wanted : !["READY_FOR_SALE", "REPLACED_WITH_NEW_VERSION", "REMOVED_FROM_SALE"].includes(v.attributes.appStoreState),
);
if (versions.length !== 1) throw new Error(`expected one ${platform.name} version, found ${versions.map((v) => v.attributes.versionString).join(", ") || "none"}`);
const [version] = versions;
console.log(`${platform.name} ${version.attributes.versionString} (${version.attributes.appStoreState})`);
const en = (await all(`/v1/appStoreVersions/${version.id}/appStoreVersionLocalizations`)).find((l) => l.attributes.locale === "en-US");

const files = slot.dir
  ? readdirSync(slot.dir).filter((f) => f.endsWith(".png")).sort().map((f) => slot.dir + f)
  : [slot.file];
// An empty capture must not wipe the slot (its placements are deleted before the new ones go in).
if (!files.length) throw new Error(`no screenshots in ${slot.dir}`);
// Processed by Apple: the only states a placement takes.
const ready = (state) => !["AWAITING_UPLOAD", "UPLOAD_COMPLETE", "FAILED", "ARCHIVED"].includes(state);

// Upload into the library: reserve, send the parts, mark uploaded, wait for Apple to process it.
const upload = async (path) => {
  const bytes = readFileSync(path);
  const image = (
    await asc("POST", `/v1/${kind.type}`, {
      data: {
        type: kind.type,
        attributes: { fileName: basename(path), fileSize: statSync(path).size, category: slot.category, ...(slot.posterFrame ? { previewFrameTimeCode: slot.posterFrame } : {}) },
        relationships: { assetLibrary: { data: { type: "appAssetLibraries", id: APP_ID } } },
      },
    })
  ).data;
  for (const op of image.attributes.uploadOperations) {
    const res = await fetch(op.url, {
      method: op.method,
      headers: Object.fromEntries(op.requestHeaders.map((h) => [h.name, h.value])),
      body: bytes.subarray(op.offset, op.offset + op.length),
    });
    if (!res.ok) throw new Error(`upload of ${path} failed: ${res.status}`);
  }
  await asc("PATCH", `/v1/${kind.type}/${image.id}`, {
    data: { type: kind.type, id: image.id, attributes: { uploaded: true } },
  });
  for (let i = 0; ; i++) {
    const { state, stateDetails } = (await asc("GET", `/v1/${kind.type}/${image.id}`)).data.attributes;
    if (state === "FAILED") throw new Error(`${basename(path)} was refused: ${JSON.stringify(stateDetails)}`);
    if (ready(state)) break;
    if (i >= 150) throw new Error(`${basename(path)} still ${state} after 5 minutes: nothing placed`);
    await new Promise((r) => setTimeout(r, 2000));
  }
  console.log(`library ← ${basename(path)} (md5 ${createHash("md5").update(bytes).digest("hex")})`);
  return image.id;
};

// A file already in the library (same name and size, processed) is placed again, not re-sent; a
// video's poster frame is set to this slot's if it differs.
const library = await all(`/v1/appAssetLibraries/${APP_ID}/${kind.collection}?limit=200`);
const images = [];
for (const f of files) {
  const have = library.find(
    (i) => i.attributes.fileName === basename(f) && i.attributes.fileSize === statSync(f).size && i.attributes.category === slot.category && ready(i.attributes.state),
  );
  if (have) console.log(`library has ${basename(f)}`);
  if (have && slot.posterFrame && have.attributes.previewFrameTimeCode !== slot.posterFrame)
    await asc("PATCH", `/v1/${kind.type}/${have.id}`, { data: { type: kind.type, id: have.id, attributes: { previewFrameTimeCode: slot.posterFrame } } });
  images.push(have ? have.id : await upload(f));
}

// Replace the slot's placements on the version with the new images, in file order.
const old = (await all(`/v1/appStoreVersionLocalizations/${en.id}/placements`)).filter(
  (p) => p.attributes.placementType === slot.placementType && p.attributes.placementGroup === slot.placementGroup,
);
for (const p of old) await asc("DELETE", `/v1/appAssetLibraryPlacements/${p.id}`);
const placed = [];
for (const id of images) {
  const p = await asc("POST", "/v1/appAssetLibraryPlacements", {
    data: {
      type: "appAssetLibraryPlacements",
      attributes: { placementType: slot.placementType, placementGroup: slot.placementGroup },
      relationships: {
        [kind.relationship]: { data: { type: kind.type, id } },
        appStoreVersionLocalization: { data: { type: "appStoreVersionLocalizations", id: en.id } },
      },
    },
  });
  placed.push(p.data.id);
}
if (placed.length > 1)
  await asc("POST", "/v1/appAssetLibraryPlacementOrderingRequests", {
    data: {
      type: "appAssetLibraryPlacementOrderingRequests",
      attributes: { placementGroup: slot.placementGroup },
      relationships: {
        orderedPlacements: { data: placed.map((id) => ({ type: "appAssetLibraryPlacements", id })) },
        appStoreVersionLocalization: { data: { type: "appStoreVersionLocalizations", id: en.id } },
      },
    },
  });
console.log(`${slot.placementType}/${slot.placementGroup}: ${placed.length} placed, ${old.length} replaced`);
