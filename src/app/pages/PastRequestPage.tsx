import { useEffect, useMemo, useState } from "react";
import { Link } from "react-router";
import { History, Plus, Trash2 } from "lucide-react";
import { toast } from "sonner";
import {
  api,
  errorMessage,
  formatDateTime,
  manilaLocalToIso,
  type FormOptions,
  type Item,
  type RequesterType,
} from "../../lib/api";
import { btnPrimary, btnSecondary, Card, ErrorBox, Field, inputCls, Loading, PageHeader, toInt } from "../components/admin/ui";

// "Record past request" (C16): requests that were handed out on paper while
// the system was down. Saved as issued, dated when they really happened.

interface Line { item_id: string; qty: string; due: string }
const blankLine = (): Line => ({ item_id: "", qty: "1", due: "" });

function nowLocal(): string {
  // current Manila time as a datetime-local value
  const s = new Intl.DateTimeFormat("sv-SE", {
    timeZone: "Asia/Manila", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit",
  }).format(new Date());
  return s.replace(" ", "T");
}

export function PastRequestPage() {
  const [items, setItems] = useState<Item[] | null>(null);
  const [options, setOptions] = useState<FormOptions | null>(null);
  const [cutoverAt, setCutoverAt] = useState<string | null | undefined>(undefined);
  const [loadErr, setLoadErr] = useState<string | null>(null);

  const [when, setWhen] = useState("");
  const [reason, setReason] = useState("Power outage");
  const [name, setName] = useState("");
  const [type, setType] = useState<RequesterType>("faculty");
  const [studentNo, setStudentNo] = useState("");
  const [contact, setContact] = useState("");
  const [college, setCollege] = useState("");
  const [department, setDepartment] = useState("");
  const [lines, setLines] = useState<Line[]>([blankLine()]);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const [saved, setSaved] = useState<{ ref_no: string; stock_deducted: boolean } | null>(null);

  useEffect(() => {
    Promise.all([api.listItems(false), api.formOptions(), api.getSettings()])
      .then(([it, fo, st]) => {
        setItems(it);
        setOptions(fo);
        setCutoverAt((st.cutover_at as string | undefined) ?? null);
      })
      .catch((e) => setLoadErr(errorMessage(e)));
  }, []);

  const byId = useMemo(() => new Map((items ?? []).map((i) => [i.id, i])), [items]);
  const chosenSection = lines.map((l) => byId.get(l.item_id)).find(Boolean)?.facility_id;

  const whenIso = when ? manilaLocalToIso(when) : null;
  const deducts = whenIso && cutoverAt ? new Date(whenIso) >= new Date(cutoverAt) : null;
  const future = whenIso ? new Date(whenIso) > new Date() : false;

  const lineProblems = lines.map((l) => {
    const it = byId.get(l.item_id);
    const q = toInt(l.qty);
    if (!it) return "Choose an item.";
    if (q === null || q < 1) return "Quantity must be at least 1.";
    if (deducts && q > it.on_hand) return `Only ${it.on_hand} on hand in the system. Record the missing delivery or a stock count first.`;
    return null;
  });
  const dupes = new Set(lines.map((l) => l.item_id).filter((id, i, a) => id && a.indexOf(id) !== i));

  const valid =
    !!whenIso && !future && reason.trim() !== "" && name.trim() !== "" &&
    lineProblems.every((p) => p === null) && dupes.size === 0 &&
    (type === "student" ? studentNo.trim() !== "" : contact.trim() !== "");

  const setLine = (i: number, patch: Partial<Line>) => setLines((ls) => ls.map((l, j) => (j === i ? { ...l, ...patch } : l)));

  const reset = () => {
    setWhen(""); setName(""); setStudentNo(""); setContact(""); setCollege(""); setDepartment("");
    setLines([blankLine()]); setErr(null);
  };

  const submit = async () => {
    setBusy(true);
    setErr(null);
    try {
      const res = await api.recordPastRequest({
        requested_at: whenIso!,
        reason: reason.trim(),
        requester_name: name.trim(),
        requester_type: type,
        student_no: type === "student" ? studentNo.trim() : null,
        contact_no: contact.trim() || null,
        college: type === "student" ? college || null : null,
        department: type === "faculty" ? department || null : null,
        items: lines.map((l) => {
          const it = byId.get(l.item_id)!;
          return { item_id: l.item_id, qty: toInt(l.qty)!, due_back: it.item_type === "borrowable" && l.due ? l.due : null };
        }),
      });
      setSaved(res);
      toast.success(`${res.ref_no} recorded.`);
      // refresh on-hand numbers for the next entry
      api.listItems(false).then(setItems).catch(() => {});
      reset();
    } catch (e) {
      setErr(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };

  if (loadErr) return <ErrorBox message={loadErr} />;
  if (!items || !options || cutoverAt === undefined) return <Loading />;

  return (
    <div className="max-w-4xl">
      <PageHeader
        title="Record past request"
        subtitle="For items handed out on paper while the system was down. They're saved as issued, on the date they really went out."
      />

      {cutoverAt === null && (
        <div className="mb-4"><ErrorBox message="The cutover hasn't run yet, so past requests can't be recorded. Enter them in the old system until then." /></div>
      )}
      {saved && (
        <div className="mb-4 rounded-lg border border-green-200 bg-green-50 p-4 text-sm text-green-900" role="status">
          Saved as <strong>{saved.ref_no}</strong>.{" "}
          {saved.stock_deducted ? "Stock was deducted, dated on the day it went out." : "History only: it was before the cutover count, which already includes it."}{" "}
          <Link className="underline" to={`/admin/inbox?status=all&q=${saved.ref_no}`}>View it</Link>
        </div>
      )}
      {err && <div className="mb-4"><ErrorBox message={err} /></div>}

      <Card className="p-5 space-y-5">
        <div className="grid sm:grid-cols-2 gap-3">
          <Field label="When the items went out" hint={cutoverAt ? `Cutover count: ${formatDateTime(cutoverAt)}` : undefined}>
            <input type="datetime-local" className={inputCls} value={when} max={nowLocal()} onChange={(e) => setWhen(e.target.value)} />
          </Field>
          <Field label="Why it's recorded late">
            <input className={inputCls} value={reason} onChange={(e) => setReason(e.target.value)} />
          </Field>
        </div>
        {whenIso && (
          <div className={`text-sm rounded-lg px-3 py-2 ${future ? "bg-red-50 text-red-800" : deducts ? "bg-blue-50 text-blue-900" : "bg-gray-100 text-gray-700"}`} data-testid="past-effect">
            {future
              ? "That's in the future."
              : deducts
                ? "After the cutover count: stock will be deducted, dated on that day."
                : "Before the cutover count: saved as history only. The count already reflects it, so stock won't change."}
          </div>
        )}

        <div className="grid sm:grid-cols-2 gap-3">
          <Field label="Requester's name"><input className={inputCls} value={name} onChange={(e) => setName(e.target.value)} /></Field>
          <Field label="Requester type">
            <select className={inputCls} value={type} onChange={(e) => setType(e.target.value as RequesterType)}>
              <option value="faculty">Faculty / staff</option>
              <option value="student">Student</option>
            </select>
          </Field>
          {type === "student" ? (
            <>
              <Field label="Student number"><input className={inputCls} value={studentNo} onChange={(e) => setStudentNo(e.target.value)} /></Field>
              <Field label="College (optional)">
                <select className={inputCls} value={college} onChange={(e) => setCollege(e.target.value)}>
                  <option value="">Not recorded</option>
                  {options.colleges.map((c) => <option key={c}>{c}</option>)}
                </select>
              </Field>
            </>
          ) : (
            <>
              <Field label="Contact number"><input className={inputCls} value={contact} onChange={(e) => setContact(e.target.value)} /></Field>
              <Field label="Department (optional)">
                <select className={inputCls} value={department} onChange={(e) => setDepartment(e.target.value)}>
                  <option value="">Not recorded</option>
                  {[...options.offices, ...options.full_access_departments].map((d) => <option key={d}>{d}</option>)}
                </select>
              </Field>
            </>
          )}
        </div>

        <div>
          <h2 className="font-semibold text-gray-900 mb-2">Items</h2>
          <div className="space-y-2">
            {lines.map((l, i) => {
              const it = byId.get(l.item_id);
              const choices = items.filter((x) => x.facility_id === chosenSection || !chosenSection || (lines.length === 1));
              return (
                <div key={i} className="border rounded-lg p-3" data-testid={`past-line-${i}`}>
                  <div className="grid sm:grid-cols-12 gap-2 items-end">
                    <div className="sm:col-span-7">
                      <Field label="Item">
                        <select className={inputCls} value={l.item_id} onChange={(e) => setLine(i, { item_id: e.target.value })} aria-label={`Item ${i + 1}`}>
                          <option value="">Choose…</option>
                          {choices.map((x) => (
                            <option key={x.id} value={x.id}>{x.item_code} · {x.description} ({x.on_hand} on hand)</option>
                          ))}
                        </select>
                      </Field>
                    </div>
                    <div className="sm:col-span-2">
                      <Field label="Qty"><input className={inputCls} inputMode="numeric" value={l.qty} onChange={(e) => setLine(i, { qty: e.target.value })} aria-label={`Quantity ${i + 1}`} /></Field>
                    </div>
                    <div className="sm:col-span-3 flex gap-2 items-end">
                      {it?.item_type === "borrowable" && (
                        <Field label="Due back"><input type="date" className={inputCls} value={l.due} onChange={(e) => setLine(i, { due: e.target.value })} /></Field>
                      )}
                      {lines.length > 1 && (
                        <button className={`${btnSecondary} ml-auto`} onClick={() => setLines((ls) => ls.filter((_, j) => j !== i))} aria-label="Remove line">
                          <Trash2 className="w-4 h-4" />
                        </button>
                      )}
                    </div>
                  </div>
                  {l.item_id && lineProblems[i] && <p className="text-xs text-red-700 mt-1">{lineProblems[i]}</p>}
                  {dupes.has(l.item_id) && <p className="text-xs text-red-700 mt-1">This item is listed twice. Combine them into one line.</p>}
                </div>
              );
            })}
          </div>
          <button className={`${btnSecondary} mt-2`} onClick={() => setLines((ls) => [...ls, blankLine()])}><Plus className="w-4 h-4" /> Add item</button>
          {chosenSection && lines.length > 1 && <p className="text-xs text-gray-500 mt-1">One request holds items from one section only.</p>}
        </div>

        <div className="flex justify-end">
          <button className={btnPrimary} onClick={submit} disabled={!valid || busy || cutoverAt === null}>
            <History className="w-4 h-4" /> {busy ? "Saving…" : "Save past request"}
          </button>
        </div>
      </Card>
    </div>
  );
}
