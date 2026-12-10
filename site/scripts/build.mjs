// Builds the static site into dist/: copies src/ and fills {{TOKENS}} in text files.
// Social cards need absolute URLs, so the origin comes from SITE_URL or the Vercel system variables.
import { cpSync, existsSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { dirname, extname, join } from "node:path";
import { fileURLToPath } from "node:url";

const siteDir = join(dirname(fileURLToPath(import.meta.url)), "..");
const srcDir = join(siteDir, "src");
const distDir = join(siteDir, "dist");
const release = JSON.parse(readFileSync(join(siteDir, "release.json"), "utf8"));

const origin = (() => {
  if (process.env.SITE_URL) {
    return process.env.SITE_URL;
  }
  const host = process.env.VERCEL_PROJECT_PRODUCTION_URL || process.env.VERCEL_URL;
  return host ? `https://${host}` : "http://localhost:4173";
})().replace(/\/+$/, "");

if (!existsSync(join(srcDir, release.file))) {
  throw new Error(`${release.file} is missing: run scripts/sync-release.mjs`);
}

const tokens = {
  SITE_URL: origin,
  VERSION: release.version,
  BUILD: String(release.build),
  APK_URL: `/${release.file}`,
  APK_NAME: release.file.split("/").pop(),
  APK_SIZE_MB: (release.sizeBytes / 1048576).toFixed(1),
  SHA256: release.sha256,
  MIN_ANDROID: release.minAndroid,
  RELEASE_DATE: release.date,
  YEAR: String(new Date().getUTCFullYear()),
};

const TEXT = new Set([".html", ".css", ".js", ".webmanifest", ".xml", ".txt", ".json"]);

const fill = (text, file) =>
  text.replace(/\{\{([A-Z0-9_]+)\}\}/g, (_, key) => {
    if (!(key in tokens)) {
      throw new Error(`Unknown token {{${key}}} in ${file}`);
    }
    return tokens[key];
  });

const walk = (dir) =>
  readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    return statSync(path).isDirectory() ? walk(path) : [path];
  });

rmSync(distDir, { recursive: true, force: true });
cpSync(srcDir, distDir, { recursive: true });
for (const file of walk(distDir).filter((f) => TEXT.has(extname(f)))) {
  writeFileSync(file, fill(readFileSync(file, "utf8"), file));
}
console.log(`dist/ built for ${origin}, TeleMux ${release.version} (${release.build})`);
