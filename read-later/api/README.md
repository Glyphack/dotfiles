# API

Keeps the Inbox as Obsidian last sent it, and the changes from the Kobo that wait for Obsidian. It is a Cloudflare Worker with one D1 database, and has no sync logic.

## Put it on Cloudflare

Install Dots in the vault first, and connect the Kobo when you have it at hand. Then run this on the Mac. Nothing else runs it.

```bash
./deploy.sh
```

It opens the browser to log in, makes the database and the token when they are not there, and puts the address in Dots and the address and the token on the Kobo. Run it again to update.
The token is kept in the Keychain. Paste it once in Dots on each device, at **Reading server token**.
On the Kobo choose **API** at **Sync with**.

If the token does not fit any more, run `npx wrangler secret delete TOKEN` and then `./deploy.sh`.

The API answers nobody until the token is set, and refuses one shorter than 32 characters.

## Run it on this machine

The same mailbox as a plain server on a SQLite file. It needs no Cloudflare account.

```bash
npm install
export TOKEN="$(openssl rand -hex 32)"
npm start &
```

**Check**, in the same terminal:

```bash
curl -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8790/inbox
```

This must answer `{"waiting":[],"articles":[]}`, and `{"error":"The token is missing or wrong."}` without the `-H` part. `kill %1` stops it.

The data is in `mailbox.sqlite` in this folder and is still there after a restart, also with another token. To change where things are:

```bash
ADDRESS=127.0.0.1 PORT=8791 DATABASE_FILE=/tmp/other.sqlite npm start
```

## Develop

```bash
npm test
npm run check
./test/deploy.test.sh   # deploy.sh, without Cloudflare
```

- `src/mailbox.ts` is all of the logic and the SQL. It knows nothing of Cloudflare.
- `src/index.ts` puts it on Cloudflare with D1, `sqlite/server.ts` on Node with SQLite. Both use `migrations/`.
- `test/contract.ts` is run against both by `npm test`. `npx vitest run --project sqlite` runs one side.

To run it in Cloudflare's own runtime, put `TOKEN=<any 32 characters or more>` in `.dev.vars`, then `npm run db:local` and `npm run dev`.
