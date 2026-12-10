// Copies the current release APK into the site and records its metadata in release.json.
// Run locally after building a release: `node site/scripts/sync-release.mjs`.
// The version comes from pubspec.yaml so the page can never drift from the app.
import { createHash } from "node:crypto";
import { copyFileSync, existsSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const siteDir = join(dirname(fileURLToPath(import.meta.url)), "..");
const repoDir = join(siteDir, "..");
const downloadsDir = join(siteDir, "src", "downloads");

const pubspec = readFileSync(join(repoDir, "pubspec.yaml"), "utf8");
const match = pubspec.match(/^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$/m);
if (!match) {
  throw new Error("pubspec.yaml has no `version: x.y.z+build` line");
}
const [, version, build] = match;

const source = join(repoDir, "releases", `telemux-${version}+${build}-release.apk`);
if (!existsSync(source)) {
  throw new Error(`Release APK not found: ${source}. Build it first.`);
}

// A plus sign in a URL path is easy to mangle, so the published name drops the build number.
const fileName = `telemux-${version}.apk`;
for (const old of readdirSync(downloadsDir).filter((f) => f.endsWith(".apk") && f !== fileName)) {
  rmSync(join(downloadsDir, old));
}
copyFileSync(source, join(downloadsDir, fileName));

const bytes = readFileSync(source);
const release = {
  version,
  build: Number(build),
  file: `downloads/${fileName}`,
  sizeBytes: statSync(source).size,
  sha256: createHash("sha256").update(bytes).digest("hex"),
  // Mirrors minSdk 30 in android/app/build.gradle.kts.
  minAndroid: "11",
  date: new Date(statSync(source).mtime).toISOString().slice(0, 10),
};
writeFileSync(join(siteDir, "release.json"), `${JSON.stringify(release, null, 2)}\n`);
console.log(`release.json: ${version} (${build}), ${(release.sizeBytes / 1048576).toFixed(1)} MB`);
