// Rubidium Semi Local manifest endpoint.
//
// iOS will only start an over-the-air install from a manifest it fetched over
// HTTPS from a site with an ordinary certificate. Semi Local serves the IPA from
// the phone over plain HTTP, so something on the public internet has to hand
// iOS the manifest that points at it. This is that something: stateless, no
// storage, no logging, and about thirty lines.
//
//   GET /genPlist?bundleid=...&name=...&version=...&fetchurl=http://192.168.1.5:5000/x.ipa
//
// It returns the manifest as XML. It only ever accepts an IPA address on a
// private network (RFC 1918, link-local, loopback, *.local), so it cannot be
// used to produce an install manifest for an app hosted somewhere else.
//
// Deploy: `npm i -g wrangler && wrangler deploy` from this folder, then put the
// resulting https:// address (ending /genPlist) in Rubidium's Settings >
// Installation > Manifest endpoint.

const PRIVATE = [
  /^10\./,
  /^192\.168\./,
  /^172\.(1[6-9]|2\d|3[01])\./,
  /^169\.254\./,
  /^127\./,
  /\.local$/i,
  /^localhost$/i,
];

function escapeXML(text) {
  return text.replace(/[<>&'"]/g, (c) => ({ "<": "&lt;", ">": "&gt;", "&": "&amp;", "'": "&apos;", '"': "&quot;" })[c]);
}

export default {
  async fetch(request) {
    const url = new URL(request.url);
    if (url.pathname !== "/genPlist" || request.method !== "GET") {
      return new Response("Not found", { status: 404 });
    }

    const bundleId = url.searchParams.get("bundleid") ?? "";
    const name = url.searchParams.get("name") ?? "";
    const version = url.searchParams.get("version") ?? "";
    const fetchUrl = url.searchParams.get("fetchurl") ?? "";
    if (!bundleId || !name || !version || !fetchUrl) {
      return new Response("Missing parameter", { status: 400 });
    }

    let ipa;
    try { ipa = new URL(fetchUrl); } catch { return new Response("Bad fetchurl", { status: 400 }); }
    if (!["http:", "https:"].includes(ipa.protocol) || !PRIVATE.some((p) => p.test(ipa.hostname))) {
      return new Response("fetchurl must be an address on a private network", { status: 400 });
    }

    const manifest = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array><dict><key>kind</key><string>software-package</string><key>url</key><string>${escapeXML(ipa.href)}</string></dict></array>
<key>metadata</key><dict>
<key>bundle-identifier</key><string>${escapeXML(bundleId)}</string>
<key>bundle-version</key><string>${escapeXML(version)}</string>
<key>kind</key><string>software</string>
<key>title</key><string>${escapeXML(name)}</string>
</dict></dict></array></dict></plist>`;

    return new Response(manifest, { headers: { "Content-Type": "text/xml; charset=utf-8", "Cache-Control": "no-store" } });
  },
};
