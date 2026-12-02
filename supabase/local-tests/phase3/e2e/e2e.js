// End-to-end run of the Phase 3 Analytics & Reports screen against the local
// emulator (../../phase2/e2e/server.js) and a Postgres copy that has all
// migrations, the cutover and the Phase 3 fixture (../01_fixture.sql) committed.
// The printed PDFs are checked by reading the downloaded files: jsPDF writes
// uncompressed text, so names and numbers appear as "(text) Tj".
const { chromium } = (() => { try { return require("playwright"); } catch { return require("playwright-core"); } })();
const { Client } = require("pg");
const assert = require("assert");
const fs = require("fs");

const APP = "http://localhost:4173";
const API = "http://localhost:54400";
const SHOTS = __dirname + "/shots";
fs.mkdirSync(SHOTS, { recursive: true });

const db = new Client({ host: process.env.PGHOST || "/tmp", port: +(process.env.PGPORT || 54329), user: "postgres", database: process.env.DB || "fle2e3" });
const q1 = async (sql, args = []) => (await db.query(sql, args)).rows[0];

// Months relative to "now" in Manila, as the fixture uses them
const manila = new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Manila" }).format(new Date()); // YYYY-MM-DD
const [Y, M] = manila.split("-").map(Number);
const period = (off) => new Date(Date.UTC(Y, M - 1 + off, 1)).toISOString().slice(0, 10);
const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
const label = (p) => `${MONTHS[Number(p.slice(5, 7)) - 1]} ${p.slice(0, 4)}`;
const lastDay = (p) => new Date(Date.UTC(Number(p.slice(0, 4)), Number(p.slice(5, 7)), 0)).getUTCDate();
const weekOf = (day) => (day <= 8 ? 1 : day <= 15 ? 2 : day <= 22 ? 3 : 4);

const results = [];
async function step(name, fn) {
  try {
    await fn();
    results.push(["PASS", name]);
    console.log("PASS", name);
  } catch (e) {
    results.push(["FAIL", name, e.message]);
    console.log("FAIL", name, "\n   ", e.message.split("\n").slice(0, 4).join("\n    "));
  }
}
const pdfText = (file) => fs.readFileSync(file, "latin1");
// PDF string literals escape ( ) and \ with a backslash
const pdfEscape = (s) => s.replace(/[()\\]/g, "\\$&");
const has = (txt, s) => txt.includes(s) || txt.includes(pdfEscape(s));

(async () => {
  await db.connect();
  const browser = await chromium.launch(process.env.BROWSER_CHANNEL ? { channel: process.env.BROWSER_CHANNEL } : {});
  const ctx = await browser.newContext({ viewport: { width: 1366, height: 900 }, acceptDownloads: true });
  ctx.setDefaultTimeout(15000);
  const page = await ctx.newPage();
  const pageErrors = [];
  page.on("pageerror", (e) => pageErrors.push(String(e)));
  const download = async (testId) => {
    const [dl] = await Promise.all([page.waitForEvent("download"), page.getByTestId(testId).click()]);
    const file = SHOTS + "/" + dl.suggestedFilename();
    await dl.saveAs(file);
    return { name: dl.suggestedFilename(), text: pdfText(file) };
  };
  const toast = (re) => page.locator("[data-sonner-toast]").filter({ hasText: re }).first().waitFor();

  await step("Admin signs in and opens Analytics", async () => {
    await page.goto(APP + "/admin/login");
    await page.getByPlaceholder("Enter admin email").fill("admin@test.local");
    await page.getByPlaceholder("Enter password").fill("admin-pass");
    await page.getByRole("button", { name: /Sign In/ }).click();
    await page.waitForURL(APP + "/admin");
    await page.getByRole("navigation", { name: "Admin" }).getByRole("link", { name: /^Analytics/ }).click();
    await page.getByRole("heading", { name: /Analytics & Reports/ }).waitFor();
    await page.getByTestId("section-reports").waitFor();
  });

  await step("Summary cards match the database", async () => {
    const want = await q1(`select
      (select count(*)::int from supply_requests where status <> 'cancelled' and requested_at >= now() - interval '7 days') as week,
      (select count(*)::int from items where is_active and on_hand = 0) as out`);
    await page.getByTestId("analytics-Requests this week").filter({ hasText: /^\d+$/ }).waitFor();
    assert.strictEqual(await page.getByTestId("analytics-Requests this week").textContent(), String(want.week));
    assert.strictEqual(await page.getByTestId("analytics-Items out of stock").textContent(), String(want.out));
  });

  await step("Item trend: JMS002 requested 8 this month (rejected counts, cancelled doesn't)", async () => {
    const row = page.getByTestId("section-item-trend").locator("tr", { hasText: "JMS002" });
    await row.waitFor();
    const cells = await row.locator("td").allTextContents();
    assert.strictEqual(cells[1], "8", cells.join(" | "));
    assert.strictEqual(cells[2], "4", cells.join(" | "));
  });

  await step("Charts render: fast-moving, departments, issued over time, stock usage", async () => {
    await page.getByTestId("section-fast-moving").getByText("Toilet Bowl Cleaner (JMS002)").waitFor();
    await page.getByTestId("section-departments").locator("svg").first().waitFor();
    await page.getByTestId("section-issue-trend").locator("svg").first().waitFor();
    const usage = page.getByTestId("section-usage");
    await usage.locator("tr", { hasText: "GYM-S-012" }).getByText("11.1%").waitFor();
    await page.screenshot({ path: SHOTS + "/p3-01-analytics.png", fullPage: true });
  });

  // ------------------------------------------------------------------ RIS
  const m3 = period(-3);
  await step("Weekly RIS (week 1): only issued lines, 23:59 on the 8th included, signatories from Settings", async () => {
    await page.getByTestId("ris-facility").selectOption("JMS");
    await page.getByTestId("ris-month").selectOption(m3);
    await page.getByTestId("ris-week").selectOption("1");
    const { name, text } = await download("ris-weekly");
    assert.match(name, new RegExp(`^RIS_JMS_${label(m3).replace(" ", "_")}_week1\\.pdf$`));
    for (const s of ["REQUISITION AND ISSUE SLIP", "JMS002", "Toilet Bowl Cleaner", "Ana Cruz", "Week 1 (1-8)",
                     `RIS No.: ${m3.slice(0, 7)}-001`, "EMILY E. ESPERO", "GRACIANO MONTIADORA"]) {
      assert.ok(has(text, s), "missing " + s);
    }
    assert.ok(!has(text, "Ben Reyes"), "week 2 line leaked into week 1");
  });

  await step("Daily RIS for the 9th shows that day's line only", async () => {
    await page.getByTestId("ris-day").fill(m3.slice(0, 8) + "09");
    const { text } = await download("ris-daily");
    assert.ok(has(text, `Date: ${m3.slice(0, 8)}09`) && has(text, "Ana Cruz"));
    assert.ok(!has(text, "Ben Reyes"));
  });

  await step("This month's RIS: requisition 6 vs issuance 4; rejected, cancelled and pending absent", async () => {
    const today = Number(manila.slice(8, 10));
    await page.getByTestId("ris-month").selectOption(period(0));
    await page.getByTestId("ris-week").selectOption(String(weekOf(today)));
    const { text } = await download("ris-weekly");
    assert.ok(has(text, "Eve Santos"), "issued request missing");
    assert.ok(has(text, "(6) Tj") && has(text, "(4) Tj") && has(text, "(0) Tj"), "requisition/issuance quantities");
    for (const s of ["Fay Tan", "Gus Yu", "Hal Uy"]) assert.ok(!has(text, s), s + " should not be on the RIS");
  });

  await step("An RIS week with nothing issued says so instead of printing a blank slip", async () => {
    await page.getByTestId("ris-facility").selectOption("GYM-S");
    await page.getByTestId("ris-month").selectOption(m3);
    await page.getByTestId("ris-week").selectOption("1");
    await page.getByTestId("ris-weekly").click();
    await toast(/Nothing was issued in week 1/);
  });

  // ------------------------------------------------------------------ SSMI + procurement
  await step("SSMI (JMS, normal): period, delivery column filled, signatories", async () => {
    await page.getByTestId("ssmi-facility").selectOption("JMS");
    await page.getByTestId("ssmi-month").selectOption(m3);
    await page.getByTestId("ssmi-filter").selectOption("normal");
    const { name, text } = await download("ssmi");
    assert.match(name, new RegExp(`^SSMI_JMS_${label(m3).replace(" ", "_")}\\.pdf$`));
    for (const s of ["SUMMARY OF SUPPLIES AND MATERIALS ISSUED", `For the Period: ${m3} to ${m3.slice(0, 8)}${lastDay(m3)}`,
                     "JMS002", "JMS005", "JMS134", "DELIVERY", "GRACIANO B. MONTIADORA", "MA. ELVIRA B. SALAMAT"]) {
      assert.ok(has(text, s), "missing " + s);
    }
  });

  await step("SSMI (GYM-S, in-demand) lists only items issued that month", async () => {
    await page.getByTestId("ssmi-facility").selectOption("GYM-S");
    await page.getByTestId("ssmi-filter").selectOption("in-demand");
    const { text } = await download("ssmi");
    assert.ok(has(text, "GYM-S-001") && has(text, "GYM-S-012"));
    assert.ok(!has(text, "GYM-S-002") && !text.includes("GYMS--"), "not issued / no section");
  });

  await step("Procurement summary lists unmet demand", async () => {
    const { text } = await download("procurement");
    assert.ok(has(text, "PROCUREMENT DECISION SUMMARY") && has(text, "ITEMS TO PROCURE") && has(text, "JMS002"));
  });

  // ------------------------------------------------------------------ monthly close
  await step("Close the cutover month and the next one from the screen", async () => {
    for (const off of [-4, -3]) {
      const p = period(off);
      await page.getByTestId(`close-${p}`).click();
      await page.getByTestId("confirm-close").click();
      await toast(new RegExp(`${label(p)} closed`));
      await page.getByTestId(`period-${p}`).getByText(/^Closed/).waitFor();
    }
    const r = await q1("select count(*)::int n from report_periods where status = 'closed'");
    assert.strictEqual(r.n, 2);
    await page.screenshot({ path: SHOTS + "/p3-02-month-close.png", fullPage: true });
  });

  await step("A delivery dated in a closed month is refused in Inventory", async () => {
    await page.getByRole("navigation", { name: "Admin" }).getByRole("link", { name: /^Inventory/ }).click();
    await page.getByTestId("item-JMS002").getByRole("button", { name: "Record delivery" }).click();
    const dlg = page.getByRole("dialog");
    await dlg.getByLabel("Quantity received").fill("3");
    await dlg.getByLabel("Received on").fill(`${m3.slice(0, 8)}20T10:00`);
    await dlg.getByRole("button", { name: "Record delivery" }).click();
    await dlg.getByText(`${label(m3)} is closed`).waitFor();
    await dlg.getByRole("button", { name: "Cancel" }).click();
  });

  await step("Reopen needs a reason; the reason is shown", async () => {
    await page.getByRole("navigation", { name: "Admin" }).getByRole("link", { name: /^Analytics/ }).click();
    await page.getByTestId(`reopen-${m3}`).click();
    assert.ok(await page.getByTestId("confirm-reopen").isDisabled(), "reason required");
    await page.getByTestId("reopen-reason").fill("late delivery slip found");
    await page.getByTestId("confirm-reopen").click();
    await toast(new RegExp(`${label(m3)} reopened`));
    await page.getByTestId(`period-${m3}`).getByText(/late delivery slip found/).waitFor();
    const r = await q1("select status, reopen_reason from report_periods where period = $1", [m3]);
    assert.deepStrictEqual(r, { status: "open", reopen_reason: "late delivery slip found" });
  });

  // ------------------------------------------------------------------ signatories
  await step("A signatory changed in Settings appears on the next SSMI", async () => {
    await page.getByRole("navigation", { name: "Admin" }).getByRole("link", { name: /^Settings/ }).click();
    await page.getByLabel("SSMI Prepared by name").fill("JUAN DELA CRUZ");
    await page.getByTestId("save-signatories").click();
    await toast(/Signatories saved/);
    const v = await q1("select value #>> '{prepared_by,name}' as n from settings where key = 'signatories'");
    assert.strictEqual(v.n, "JUAN DELA CRUZ");
    await page.getByRole("navigation", { name: "Admin" }).getByRole("link", { name: /^Analytics/ }).click();
    await page.getByTestId("ssmi-facility").selectOption("JMS");
    await page.getByTestId("ssmi-month").selectOption(m3);
    await page.getByTestId("ssmi-filter").selectOption("normal");
    const { text } = await download("ssmi");
    assert.ok(has(text, "JUAN DELA CRUZ") && !has(text, "GRACIANO B. MONTIADORA"));
  });

  // ------------------------------------------------------------------ hygiene
  await step("Analytics and Settings use only RPC calls (no direct table reads)", async () => {
    const log = await (await fetch(API + "/__log")).json();
    const direct = log.filter((x) => x.unexpected && !x.unexpected.includes("realtime"));
    assert.deepStrictEqual(direct, []);
    const used = new Set(log.filter((x) => x.fn).map((x) => x.fn));
    for (const fn of ["admin_report_ris", "admin_report_month", "admin_procurement_summary", "close_month", "reopen_month",
                      "admin_list_report_periods", "admin_issue_trend", "admin_consumption"]) {
      assert.ok(used.has(fn), "never called " + fn);
    }
  });

  await step("Phone width: Analytics has no horizontal page scroll", async () => {
    const m = await browser.newContext({ viewport: { width: 390, height: 844 }, storageState: await ctx.storageState() });
    const p = await m.newPage();
    await p.goto(APP + "/admin/analytics");
    await p.getByTestId("section-reports").waitFor();
    await p.getByTestId("month-close").waitFor();
    const over = await p.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
    await p.screenshot({ path: SHOTS + "/p3-03-analytics-phone.png", fullPage: true });
    assert.ok(over <= 1, `page scrolls sideways by ${over}px`);
    await m.close();
  });

  await step("No page errors", async () => {
    assert.deepStrictEqual(pageErrors, []);
  });

  await step("On hand equals the ledger total; GYMS-- items have no movements", async () => {
    const r = await q1(`select
      (select count(*)::int from items i where on_hand <> coalesce((select sum(qty_change) from stock_movements s where s.item_id = i.id), 0)) as bad,
      (select count(*)::int from stock_movements s join items i on i.id = s.item_id where i.item_code like 'GYMS--%') as gyms`);
    assert.deepStrictEqual(r, { bad: 0, gyms: 0 });   // counted 0 at cutover, never touched since
  });

  await browser.close();
  await db.end();
  const failed = results.filter((r) => r[0] === "FAIL").length;
  console.log(`\n${results.length - failed} passed, ${failed} failed`);
  process.exit(failed ? 1 : 0);
})();
