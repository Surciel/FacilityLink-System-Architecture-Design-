# Phase 2 end-to-end checks

A local stand-in for the Supabase API (`server.js`: RPC calls and password sign-in, no realtime) runs the real database functions on a local Postgres copy. `e2e.js` drives the built app with Playwright.

1. Set up the local test database as for Phase 1 (baseline, live data, all migrations, both cutover scripts). `reset.sh` does this given `FRESH` and `CUT` scripts, then seeds stock and 25 pending requests and starts `server.js` (needs `npm install pg`).
2. Build the app against it: `VITE_SUPABASE_URL=http://localhost:54400 VITE_SUPABASE_KEY=test npx vite build --outDir /tmp/e2e-build`, then `npx vite preview --outDir /tmp/e2e-build --port 4173`.
3. `node e2e.js` (30 checks; screenshots go to `shots/`).

Test accounts exist only in `server.js`. Nothing here touches the live project.
