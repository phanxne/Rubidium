# Manifest endpoint (Semi Local)

Semi Local installs serve only the IPA from the phone, over plain HTTP. iOS still
needs the install *manifest* from an HTTPS site with an ordinary certificate, so
Rubidium asks an endpoint you run to build it. Rubidium ships with none
configured, so nothing contacts any third party until you set one.

`worker.js` is a complete endpoint for Cloudflare Workers: stateless, nothing
stored, and it refuses any IPA address that is not on a private network.

```
cd Tools/manifest-endpoint
npx wrangler deploy
```

Then in Rubidium: Settings > Installation > Install Method: Semi Local >
Manifest endpoint, and enter `https://<your-worker>.workers.dev/genPlist`.

What the endpoint sees on each install: the app's bundle identifier, name and
version, and the phone's local address. The app itself never leaves the phone.
iOS's install prompt names the endpoint's host ("<your-worker>.workers.dev would
like to install ...").

Any HTTPS service that answers `GET /genPlist?bundleid=&name=&version=&fetchurl=`
with the manifest XML works; the worker is just the smallest one.
