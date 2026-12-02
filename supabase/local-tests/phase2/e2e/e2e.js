// End-to-end run of the Phase 2 screens against the local emulator + Postgres copy.
// playwright, or playwright-core with an installed browser (BROWSER_CHANNEL=msedge / chrome)
const { chromium } = (() => { try { return require("playwright"); } catch { return require("playwright-core"); } })();
const { Client } = require("pg");
const assert = require("assert");

const APP = "http://localhost:4173";
const SHOTS = __dirname + "/shots";
require("fs").mkdirSync(SHOTS, { recursive: true });

const db = new Client({ host: process.env.PGHOST || "/tmp", port: +(process.env.PGPORT || 54329), user: "postgres", database: process.env.DB || "fle2e" });
const q1 = async (sql, args = []) => (await db.query(sql, args)).rows[0];
const onHand = async (code) => (await q1("select on_hand from items where item_code = $1", [code])).on_hand;

const results = [];
const nav = (p, name) => p.getByRole("navigation", { name: "Admin" }).getByRole("link", { name: new RegExp("^" + name) }).click();
async function pickOption(sel, re) {
  const opts = await sel.locator("option").evaluateAll((os) => os.map((o) => ({ v: o.value, t: o.textContent })));
  const o = opts.find((x) => re.test(x.t));
  if (!o) throw new Error("no option " + re);
  await sel.selectOption(o.v);
}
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

(async () => {
  await db.connect();
  const browser = await chromium.launch(process.env.BROWSER_CHANNEL ? { channel: process.env.BROWSER_CHANNEL } : {});
  const ctx = await browser.newContext({ viewport: { width: 1366, height: 900 } });
  ctx.setDefaultTimeout(10000);
  const page = await ctx.newPage();
  const consoleErrors = [];
  page.on("pageerror", (e) => consoleErrors.push(String(e)));

  // ------------------------------------------------------------------ request page
  let studentRef;
  await step("Student submits a request from the request page (ref number shown)", async () => {
    await page.goto(APP + "/");
    await page.getByPlaceholder("Enter your full name").fill("Juan Dela Cruz");
    await page.getByRole("button", { name: "Student", exact: true }).click();
    await page.getByPlaceholder("XXXX-XXXXX").fill("202612345");
    // colleges come from Settings
    const college = page.locator("select").first();
    await college.selectOption({ label: "College of Engineering" });
    await page.getByRole("button", { name: /Next: Request Materials/ }).click();
    // pick by description dropdown
    await page.getByLabel("Open item description picker").first().click();
    const opts = page.locator("div[style*='position: fixed'] button");
    const texts = await opts.allTextContents();
    assert.ok(texts.length === 36, `students should see 36 GYM-S items, saw ${texts.length}`);
    assert.ok(texts.every((t) => t.includes("GYM-S-")), "only GYM-S items");
    await page.locator("div[style*='position: fixed'] button", { hasText: "Soft ball" }).click();
    // second line by typing code
    await page.getByRole("button", { name: "Add another item" }).click();
    await page.getByLabel("Item code 2").fill("GYM-S-002");
    await page.getByRole("button", { name: "GYM-S-002", exact: true }).click();
    const qtyInputs = page.locator("tbody tr td:nth-child(5) input");
    await qtyInputs.nth(0).fill("3");
    await qtyInputs.nth(1).fill("2");
    await page.screenshot({ path: SHOTS + "/01-request-items.png" });
    await page.getByRole("button", { name: /Submit Request/ }).click();
    await page.getByTestId("ref-no").waitFor();
    studentRef = (await page.getByTestId("ref-no").textContent()).trim();
    assert.match(studentRef, /^FL-\d{4}-\d{6}$/);
    const r = await q1("select status, college, student_no, (select count(*) from request_items where request_id = s.id)::int n from supply_requests s where ref_no = $1", [studentRef]);
    assert.deepStrictEqual(r, { status: "pending", college: "College of Engineering", student_no: "2026-12345", n: 2 });
    await page.screenshot({ path: SHOTS + "/02-request-done.png" });
  });

  await step("Office staff see only the 8 office items", async () => {
    await page.goto(APP + "/");
    await page.getByPlaceholder("Enter your full name").fill("Maria Santos");
    await page.getByRole("button", { name: "Employee", exact: true }).click();
    await page.getByPlaceholder("+63 XXX XXX XXXX").fill("+63 917 555 0101");
    await page.locator("select").first().selectOption("IT Department");
    await page.getByRole("button", { name: /Next: Request Materials/ }).click();
    await page.getByLabel("Open item description picker").first().click();
    const n = await page.locator("div[style*='position: fixed'] button").count();
    assert.strictEqual(n, 8);
  });

  // ------------------------------------------------------------------ admin guard
  await step("Admin pages redirect to sign-in when signed out", async () => {
    await page.goto(APP + "/admin/inventory");
    await page.waitForURL(/\/admin\/login/);
  });

  await step("A signed-in non-admin is refused", async () => {
    await page.getByPlaceholder("Enter admin email").fill("staff@test.local");
    await page.getByPlaceholder("Enter password").fill("staff-pass");
    await page.getByRole("button", { name: /Sign In/ }).click();
    await page.getByText("You do not have admin access").waitFor();
    assert.match(page.url(), /\/admin\/login/);
  });

  await step("Admin signs in and sees the dashboard", async () => {
    await page.getByPlaceholder("Enter admin email").fill("admin@test.local");
    await page.getByPlaceholder("Enter password").fill("admin-pass");
    await page.getByRole("button", { name: /Sign In/ }).click();
    await page.waitForURL(APP + "/admin");
    await page.getByTestId("stat-Pending requests").waitFor();
    assert.strictEqual(await page.getByTestId("stat-Pending requests").textContent(), "26");
    await page.screenshot({ path: SHOTS + "/03-dashboard.png" });
  });

  await step("No admin role is kept in localStorage", async () => {
    const role = await page.evaluate(() => localStorage.getItem("facility_link_role"));
    assert.strictEqual(role, null);
  });

  // ------------------------------------------------------------------ inbox
  await step("Inbox pages on the server: 20 per page, page 2 has the rest", async () => {
    await nav(page, "Inbox");
    await page.getByTestId("inbox-range").waitFor();
    assert.strictEqual(await page.getByTestId("inbox-range").textContent(), "1–20 of 26");
    await page.getByRole("button", { name: /Next/ }).click();
    await page.waitForFunction(() => document.querySelector("[data-testid=inbox-range]")?.textContent === "21–26 of 26");
    await page.getByRole("button", { name: /Previous/ }).click();
    await page.waitForFunction(() => document.querySelector("[data-testid=inbox-range]")?.textContent === "1–20 of 26");
  });

  await step("Inbox search finds the student's request", async () => {
    await page.getByLabel("Search requests").fill("dela cruz");
    await page.waitForFunction(() => document.querySelector("[data-testid=inbox-range]")?.textContent === "1–1 of 1");
    await page.getByTestId(`request-${studentRef}`).waitFor();
    await page.screenshot({ path: SHOTS + "/04-inbox.png" });
  });

  await step("Approve & issue with a cut and a due date deducts stock", async () => {
    const before = { ball: await onHand("GYM-S-003"), cock: await onHand("GYM-S-002") };
    await page.getByRole("button", { name: /Approve & issue/ }).click();
    await page.getByLabel("Quantity to issue for GYM-S-003").fill("2");
    const line = page.getByTestId("approve-line-GYM-S-003");
    await line.locator("select").selectOption("only_available");
    await line.locator("input[type=date]").fill("2030-01-15");
    await page.screenshot({ path: SHOTS + "/05-approve.png" });
    await page.getByRole("button", { name: /^Issue 4$/ }).click();
    await page.getByText(`${studentRef} issued`).waitFor();
    assert.strictEqual(await onHand("GYM-S-003"), before.ball - 2);
    assert.strictEqual(await onHand("GYM-S-002"), before.cock - 2);
    const li = await q1("select qty_requested, qty_approved, qty_reason, due_back::text from request_items ri join items i on i.id = ri.item_id where i.item_code = 'GYM-S-003' and ri.request_id = (select id from supply_requests where ref_no = $1)", [studentRef]);
    assert.deepStrictEqual(li, { qty_requested: 3, qty_approved: 2, qty_reason: "only_available", due_back: "2030-01-15" });
  });

  await step("Issuing more than on hand is blocked in the dialog", async () => {
    await page.getByLabel("Search requests").fill("");
    await page.waitForFunction(() => document.querySelector("[data-testid=inbox-range]")?.textContent === "1–20 of 25");
    await page.getByRole("button", { name: /Approve & issue/ }).first().click();
    await page.getByLabel("Quantity to issue for JMS134").fill("999");
    await page.getByText("Only 200 on hand.").waitFor();
    assert.ok(await page.getByRole("button", { name: /^Issue 999$/ }).isDisabled());
    await page.getByRole("button", { name: "Back" }).click();
  });

  await step("Reject needs a reason and saves it", async () => {
    const card = page.locator("[data-testid^=request-]").first();
    const ref = (await card.getAttribute("data-testid")).replace("request-", "");
    await card.getByRole("button", { name: /Reject/ }).click();
    assert.ok(await page.getByRole("button", { name: "Reject request" }).isDisabled());
    await page.getByRole("dialog").locator("textarea").fill("Duplicate request");
    await page.getByRole("button", { name: "Reject request" }).click();
    await page.getByText(`${ref} rejected`).waitFor();
    await page.getByTestId(`request-${ref}`).waitFor({ state: "detached" });
    const r = await q1("select status, reject_reason from supply_requests where ref_no = $1", [ref]);
    assert.deepStrictEqual(r, { status: "rejected", reject_reason: "Duplicate request" });
  });

  await step("Cancel a stale request", async () => {
    const card = page.locator("[data-testid^=request-]").first();
    const ref = (await card.getAttribute("data-testid")).replace("request-", "");
    await card.getByRole("button", { name: /Cancel/ }).click();
    await page.getByRole("button", { name: "Cancel request" }).click();
    await page.getByText(`${ref} cancelled`).waitFor();
    await page.getByTestId(`request-${ref}`).waitFor({ state: "detached" });
    assert.strictEqual((await q1("select status from supply_requests where ref_no = $1", [ref])).status, "cancelled");
  });

  await step("Issued tab shows the issued request with quantities", async () => {
    await page.getByRole("tab", { name: "Issued" }).click();
    await page.getByTestId(`request-${studentRef}`).waitFor();
  });

  // ------------------------------------------------------------------ loans
  await step("Lent out: partial return, then lost with a note closes the loan", async () => {
    await nav(page, "Lent out");
    const row = page.getByTestId(`loan-${studentRef}-GYM-S-003`);
    await row.waitFor();
    const before = await onHand("GYM-S-003");
    await row.getByRole("button", { name: /Return/ }).click();
    const dlg = page.getByRole("dialog");
    await dlg.locator("input").nth(0).fill("1");
    await dlg.getByRole("button", { name: "Record return" }).click();
    await page.getByText("1 still out").waitFor();
    assert.strictEqual(await onHand("GYM-S-003"), before + 1);
    await row.getByRole("button", { name: /Return/ }).click();
    await dlg.locator("input").nth(0).fill("0");
    await dlg.locator("input").nth(1).fill("1");
    assert.ok(await dlg.getByRole("button", { name: "Record return" }).isDisabled(), "lost needs a note");
    await dlg.locator("input").nth(2).fill("Ball punctured");
    await dlg.getByRole("button", { name: "Record return" }).click();
    await page.getByText("Loan closed").waitFor();
    assert.strictEqual(await onHand("GYM-S-003"), before + 1);
    assert.strictEqual(await row.count(), 0);
  });

  // ------------------------------------------------------------------ inventory
  await step("Inventory: add item with a starting count (opening movement)", async () => {
    await nav(page, "Inventory");
    await page.getByTestId("item-JMS010").waitFor();
    await page.getByRole("button", { name: /Add item/ }).click();
    const dlg = page.getByRole("dialog");
    await dlg.locator("input").nth(0).fill("jms900");
    await dlg.locator("input").nth(1).fill("E2E test mop");
    await dlg.getByLabel(/Starting count/).fill("12");
    await dlg.getByLabel(/Unit cost/).fill("45.50");
    await dlg.getByRole("button", { name: "Save" }).click();
    await page.getByText("JMS900 added").waitFor();
    assert.strictEqual(await page.getByTestId("onhand-JMS900").textContent(), "12");
    const m = await q1("select kind, qty_change from stock_movements where item_id = (select id from items where item_code = 'JMS900')");
    assert.deepStrictEqual(m, { kind: "OPENING", qty_change: 12 });
  });

  await step("Inventory: edit code, type and cost (stock untouched)", async () => {
    await page.getByTestId("item-JMS900").getByRole("button", { name: "Edit" }).click();
    const dlg = page.getByRole("dialog");
    await dlg.locator("input").nth(0).fill("JMS900A");
    await dlg.getByLabel("Type").selectOption("borrowable");
    await dlg.getByLabel(/Unit cost/).fill("50");
    await dlg.getByRole("button", { name: "Save" }).click();
    await page.getByText("JMS900A saved").waitFor();
    const r = await q1("select item_type, to_char(unit_cost, 'FM999990.00') unit_cost, on_hand from items where item_code = 'JMS900A'");
    assert.deepStrictEqual(r, { item_type: "borrowable", unit_cost: "50.00", on_hand: 12 });
  });

  await step("Inventory: delivery, adjustment with reason, stock count", async () => {
    const row = () => page.getByTestId("item-JMS900A");
    await row().getByRole("button", { name: "Record delivery" }).click();
    let dlg = page.getByRole("dialog");
    await dlg.getByLabel("Quantity received").fill("8");
    await dlg.getByRole("button", { name: "Record delivery" }).click();
    await page.getByText("JMS900A now 20").waitFor();

    await row().getByRole("button", { name: "Adjust" }).click();
    dlg = page.getByRole("dialog");
    await dlg.getByLabel("Quantity").fill("3");
    assert.ok(await dlg.getByRole("button", { name: "Save adjustment" }).isDisabled(), "reason required");
    await dlg.getByLabel(/Reason/).fill("Water damage");
    await dlg.getByRole("button", { name: "Save adjustment" }).click();
    await page.getByText("JMS900A now 17").waitFor();

    await row().getByRole("button", { name: "Stock count" }).click();
    dlg = page.getByRole("dialog");
    await dlg.getByLabel("Counted").fill("15");
    await dlg.getByRole("button", { name: "Save count" }).click();
    await page.getByText(/Count saved \(-2\)/).waitFor();
    await page.waitForFunction(() => document.querySelector("[data-testid=onhand-JMS900A]")?.textContent === "15");
  });

  await step("Inventory: history lists every movement", async () => {
    await page.getByTestId("item-JMS900A").getByRole("button", { name: "History" }).click();
    const dlg = page.getByRole("dialog");
    await dlg.locator("tbody tr").first().waitFor();
    assert.strictEqual(await dlg.locator("tbody tr").count(), 4);
    const txt = await dlg.textContent();
    for (const s of ["Opening count", "Delivery", "Adjustment", "Water damage", "-2", "+8"]) assert.ok(txt.includes(s), s);
    await page.screenshot({ path: SHOTS + "/06-history.png" });
    await dlg.getByRole("button", { name: "Close" }).click();
  });

  await step("Inventory: archive hides the item from the request list; restore brings it back", async () => {
    await page.getByTestId("item-JMS010").getByRole("button", { name: "Archive" }).click();
    await page.getByRole("dialog").getByRole("button", { name: "Archive" }).click();
    await page.getByText("JMS010 archived").waitFor();
    await page.getByTestId("item-JMS010").waitFor({ state: "detached" });
    assert.strictEqual(await page.getByTestId("item-JMS010").count(), 0);
    const n = await q1("select count(*)::int n from public.list_requestable_items('faculty', 'Utility worker') where item_code = 'JMS010'");
    assert.strictEqual(n.n, 0);
    await page.getByLabel("Show archived").click();
    await page.getByTestId("item-JMS010").waitFor();
    assert.ok(await page.getByLabel("Show archived").isChecked());
    await page.getByTestId("item-JMS010").getByRole("button", { name: "Restore" }).click();
    await page.getByText("JMS010 restored").waitFor();
    await page.screenshot({ path: SHOTS + "/07-inventory.png" });
  });

  // ------------------------------------------------------------------ past requests
  await step("Record past request before the cutover: history only", async () => {
    await nav(page, "Record past request");
    const before = await onHand("JMS134");
    const dt = await q1("select to_char((now() - interval '3 days') at time zone 'Asia/Manila', 'YYYY-MM-DD\"T\"HH24:MI') v");
    await page.locator("input[type=datetime-local]").fill(dt.v);
    await page.getByTestId("past-effect").getByText(/history only/).waitFor();
    await page.getByLabel("Requester's name").fill("Outage Person");
    await page.getByLabel("Contact number").fill("+63 917 000 9999");
    await pickOption(page.getByLabel("Item 1"), /JMS134/);
    await page.getByLabel("Quantity 1").fill("4");
    await page.getByRole("button", { name: /Save past request/ }).click();
    await page.getByText(/History only/).waitFor();
    assert.strictEqual(await onHand("JMS134"), before);
  });

  await step("Record past request after the cutover: stock deducted on that date", async () => {
    const before = await onHand("JMS134");
    const dt = await q1("select to_char((now() - interval '1 day') at time zone 'Asia/Manila', 'YYYY-MM-DD\"T\"HH24:MI') v");
    await page.locator("input[type=datetime-local]").fill(dt.v);
    await page.getByTestId("past-effect").getByText(/will be deducted/).waitFor();
    await page.getByLabel("Requester's name").fill("Outage Person Two");
    await page.getByLabel("Contact number").fill("+63 917 000 9998");
    await pickOption(page.getByLabel("Item 1"), /JMS134/);
    await page.getByLabel("Quantity 1").fill("5");
    await page.screenshot({ path: SHOTS + "/08-past-request.png" });
    await page.getByRole("button", { name: /Save past request/ }).click();
    await page.getByText(/Stock was deducted/).waitFor();
    assert.strictEqual(await onHand("JMS134"), before - 5);
    const m = await q1("select (occurred_at < now() - interval '20 hours') old from stock_movements where kind = 'ISSUE' order by created_at desc, id desc limit 1");
    assert.ok(m.old, "ISSUE dated on the original day");
  });

  // ------------------------------------------------------------------ settings
  await step("Settings: add an office; the request page shows it", async () => {
    await nav(page, "Settings");
    await page.getByLabel("Add to Offices (faculty and staff)").fill("Clinic");
    const box = page.getByTestId("list-Offices (faculty and staff)");
    await box.getByRole("button", { name: /Add/ }).first().click();
    await box.getByRole("button", { name: /Save/ }).click();
    await page.getByText("Offices saved").waitFor();
    const v = await q1("select value from settings where key = 'offices'");
    assert.ok(v.value.includes("Clinic"));
  });

  await step("Settings: request limit validation and save", async () => {
    const inp = page.getByLabel("Requests per hour, per student or contact number");
    await inp.fill("0");
    const save = inp.locator("xpath=ancestor::div[contains(@class,'flex')][1]").getByRole("button", { name: /Save/ });
    assert.ok(await save.isDisabled());
    await inp.fill("8");
    await save.click();
    await page.getByText("Request limit saved").waitFor();
    assert.strictEqual((await q1("select value from settings where key = 'max_requests_per_hour'")).value, 8);
    await page.screenshot({ path: SHOTS + "/09-settings.png", fullPage: true });
  });

  await step("New screens use only RPC calls (no direct table reads or writes)", async () => {
    const log = await (await fetch("http://localhost:54400/__log")).json();
    const direct = log.filter((x) => x.unexpected && !x.unexpected.includes("realtime"));
    assert.deepStrictEqual(direct, []);
  });

  await step("Analytics still opens inside the shared layout", async () => {
    await nav(page, "Analytics Report");
    await page.getByRole("heading", { name: /Analytics & Reports/ }).waitFor();
    assert.strictEqual(await page.locator("header").count(), 1, "only the layout's header");
  });

  await step("Request page lists the new office", async () => {
    const p2 = await ctx.newPage();
    await p2.goto(APP + "/");
    await p2.getByRole("button", { name: "Employee", exact: true }).click();
    const opts = await p2.locator("select").first().locator("option").allTextContents();
    assert.ok(opts.includes("Clinic"), opts.join(","));
    await p2.close();
  });

  await step("Phone width: Inbox has no horizontal page scroll", async () => {
    const m = await browser.newContext({ viewport: { width: 390, height: 844 }, storageState: await ctx.storageState() });
    const p = await m.newPage();
    await p.goto(APP + "/admin/inbox");
    await p.getByTestId("inbox-range").waitFor();
    const over = await p.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
    await p.screenshot({ path: SHOTS + "/10-inbox-phone.png" });
    assert.ok(over <= 1, `page scrolls sideways by ${over}px`);
    await m.close();
  });

  await step("Signing out returns to the sign-in page", async () => {
    await page.getByRole("button", { name: /Sign out/ }).click();
    await page.waitForURL(/\/admin\/login/);
  });

  await step("No page errors", async () => {
    assert.deepStrictEqual(consoleErrors, []);
  });

  await step("On hand equals the ledger total for every item", async () => {
    const r = await q1("select count(*)::int n from items i where on_hand <> coalesce((select sum(qty_change) from stock_movements s where s.item_id = i.id), 0)");
    assert.strictEqual(r.n, 0);
  });

  await browser.close();
  await db.end();
  const failed = results.filter((r) => r[0] === "FAIL").length;
  console.log(`\n${results.length - failed} passed, ${failed} failed`);
  process.exit(failed ? 1 : 0);
})();
