# Phase 3 end-to-end checks

Drives the Analytics & Reports screen in a real browser against the Phase 2 API stand-in (`../../phase2/e2e/server.js`), on a local Postgres copy that has all migrations, the cutover, and the Phase 3 fixture (`../01_fixture.sql`) committed.

1. `reset.sh` builds that database (default name `fle2e3`) and starts the stand-in on port 54400. It needs the `FRESH` and `CUT` helper scripts described in the Phase 2 e2e README.
2. Build and serve the app against the stand-in:
   - `VITE_SUPABASE_URL=http://localhost:54400 VITE_SUPABASE_KEY=test npx vite build --outDir /tmp/e2e-build`
   - `npx vite preview --outDir /tmp/e2e-build --port 4173`
3. Run `DB=fle2e3 node e2e.js`. Downloaded PDFs and screenshots go to `shots/`.
   - It needs `pg` and `playwright`, or `playwright-core` with an installed browser (`BROWSER_CHANNEL=msedge` or `chrome`).
   - On Windows, set `PGHOST=localhost`.

The PDFs are checked by reading the downloaded files. jsPDF writes text uncompressed, so names and quantities can be found in the bytes. Run it once per reset: it closes and reopens months and changes a signatory.

Nothing here touches the live project.
