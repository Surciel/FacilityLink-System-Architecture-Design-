import { useCallback, useEffect, useState } from "react";
import { Link } from "react-router";
import { ArrowDown, ArrowUp, Plus, Save, X } from "lucide-react";
import { toast } from "sonner";
import {
  api, errorMessage, formatDateTime,
  type EditableSetting, type Facility, type Settings, type SignatoryKey, type Signatories,
} from "../../lib/api";
import { btnPrimary, btnSecondary, Card, ErrorBox, Field, inputCls, Loading, PageHeader } from "../components/admin/ui";

// Settings (C15): the rules the request page and the Inbox follow, kept in
// the database instead of the code.

export function SettingsPage() {
  const [settings, setSettings] = useState<Settings | null>(null);
  const [facilities, setFacilities] = useState<Facility[]>([]);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const [s, f] = await Promise.all([api.getSettings(), api.listFacilities()]);
      setSettings(s);
      setFacilities(f);
      setError(null);
    } catch (e) {
      setError(errorMessage(e));
    }
  }, []);
  useEffect(() => {
    load();
  }, [load]);

  const save = async (key: EditableSetting, value: unknown, label: string) => {
    try {
      await api.updateSetting(key, value);
      setSettings((s) => (s ? { ...s, [key]: value } : s));
      toast.success(`${label} saved.`);
      return true;
    } catch (e) {
      toast.error(errorMessage(e));
      return false;
    }
  };

  if (error && !settings) return <ErrorBox message={error} onRetry={load} />;
  if (!settings) return <Loading />;

  const sectionName = (code: string) => facilities.find((f) => f.code === code)?.name ?? code;

  return (
    <div className="max-w-3xl space-y-6">
      <PageHeader title="Settings" subtitle="Rules the request page, the Inbox and the printed reports follow. Changes apply right away." />

      <Card className="p-5 space-y-4">
        <h2 className="font-semibold text-gray-900">Issuing</h2>
        <label className="flex items-start gap-3">
          <input
            type="checkbox"
            className="mt-1"
            checked={!!settings.allow_over_issue}
            onChange={(e) => save("allow_over_issue", e.target.checked, "Over-issue setting")}
            aria-label="Allow issuing more than requested"
          />
          <span>
            <span className="font-medium">Allow issuing more than requested</span>
            <span className="block text-sm text-gray-600">When on, the admin can give more than was asked for, with a reason. Off by default.</span>
          </span>
        </label>
        <NumberSetting
          label="Requests per hour, per student or contact number"
          hint="Stops the request page from being flooded. 1 to 100."
          value={settings.max_requests_per_hour}
          onSave={(n) => save("max_requests_per_hour", n, "Request limit")}
        />
      </Card>

      <Card className="p-5 space-y-5">
        <div>
          <h2 className="font-semibold text-gray-900">Request page lists</h2>
          <p className="text-sm text-gray-600">The choices people see on the request form.</p>
        </div>
        <ListSetting label="Colleges (students)" value={settings.colleges ?? []} onSave={(v) => save("colleges", v, "Colleges")} />
        <ListSetting label="Offices (faculty and staff)" value={settings.offices ?? []} onSave={(v) => save("offices", v, "Offices")} />
        <ListSetting
          label="Departments that may request every item"
          hint={<>Everyone else in faculty and staff sees only the items marked "Office staff may request" in <Link className="underline" to="/admin/inventory">Inventory</Link>.</>}
          value={settings.full_access_departments ?? []}
          onSave={(v) => save("full_access_departments", v, "Full-access departments")}
        />
      </Card>

      {settings.signatories && (
        <SignatoriesSetting value={settings.signatories} onSave={(v) => save("signatories", v, "Signatories")} />
      )}

      <Card className="p-5 space-y-2 text-sm">
        <h2 className="font-semibold text-gray-900 text-base">Fixed by the system</h2>
        {settings.facility_by_requester_type && (
          <p className="text-gray-700">
            Students request from <strong>{sectionName(settings.facility_by_requester_type.student)}</strong>; faculty and staff from{" "}
            <strong>{sectionName(settings.facility_by_requester_type.faculty)}</strong>.
          </p>
        )}
        <p className="text-gray-700">
          Cutover count: <strong>{settings.cutover_at ? formatDateTime(settings.cutover_at as string) : "not run yet"}</strong>.
          Past requests dated before it are history only; later ones deduct stock.
        </p>
      </Card>
    </div>
  );
}

const SIGNATORY_ROLES: { key: SignatoryKey; form: string; role: string }[] = [
  { key: "prepared_by", form: "SSMI", role: "Prepared by" },
  { key: "noted_by", form: "SSMI", role: "Noted by" },
  { key: "posted_by", form: "SSMI", role: "Posted in the SLC by" },
  { key: "ris_requested_by", form: "RIS", role: "Requested by" },
  { key: "ris_approved_by", form: "RIS", role: "Approved by" },
  { key: "ris_issued_by", form: "RIS", role: "Issued by" },
  { key: "ris_received_by", form: "RIS", role: "Received by" },
];

// Who signs the printed SSMI and RIS (Phase 3). Printed exactly as typed.
function SignatoriesSetting({ value, onSave }: { value: Signatories; onSave: (v: Signatories) => Promise<boolean> }) {
  const [draft, setDraft] = useState<Signatories>(value);
  useEffect(() => setDraft(value), [value]);
  const dirty = JSON.stringify(draft) !== JSON.stringify(value);
  const ok = SIGNATORY_ROLES.every((r) => draft[r.key].name.trim() !== "");
  const set = (key: SignatoryKey, field: "name" | "designation", v: string) =>
    setDraft((d) => ({ ...d, [key]: { ...d[key], [field]: v } }));
  return (
    <Card className="p-5 space-y-4">
      <div data-testid="signatories">
        <h2 className="font-semibold text-gray-900">Report signatories</h2>
        <p className="text-sm text-gray-600">Names and titles printed on the SSMI and RIS. Update them when staff change.</p>
        <div className="mt-4 space-y-3">
          {SIGNATORY_ROLES.map((r) => (
            <div key={r.key} className="grid sm:grid-cols-[10rem_1fr_1fr] gap-2 items-center">
              <span className="text-sm text-gray-700"><span className="text-gray-400">{r.form}</span> {r.role}</span>
              <input className={inputCls} value={draft[r.key].name} placeholder="Name (required)"
                onChange={(e) => set(r.key, "name", e.target.value)} aria-label={`${r.form} ${r.role} name`} />
              <input className={inputCls} value={draft[r.key].designation} placeholder="Designation"
                onChange={(e) => set(r.key, "designation", e.target.value)} aria-label={`${r.form} ${r.role} designation`} />
            </div>
          ))}
        </div>
        <div className="flex justify-end mt-4">
          <button className={btnPrimary} disabled={!dirty || !ok} onClick={() => onSave(draft)} data-testid="save-signatories">
            <Save className="w-4 h-4" /> Save signatories
          </button>
        </div>
      </div>
    </Card>
  );
}

function NumberSetting({ label, hint, value, onSave }: { label: string; hint: string; value: number; onSave: (n: number) => Promise<boolean> }) {
  const [text, setText] = useState(String(value));
  const n = /^\d+$/.test(text) ? parseInt(text, 10) : NaN;
  const ok = n >= 1 && n <= 100;
  return (
    <div className="flex items-end gap-2">
      <div className="w-64">
        <Field label={label} hint={hint}>
          <input className={inputCls} inputMode="numeric" value={text} onChange={(e) => setText(e.target.value)} aria-label={label} />
        </Field>
      </div>
      <button className={`${btnSecondary} mb-5`} disabled={!ok || n === value} onClick={() => onSave(n)}>
        <Save className="w-4 h-4" /> Save
      </button>
    </div>
  );
}

function ListSetting({ label, hint, value, onSave }: {
  label: string; hint?: React.ReactNode; value: string[]; onSave: (v: string[]) => Promise<boolean>;
}) {
  const [list, setList] = useState<string[]>(value);
  const [adding, setAdding] = useState("");
  useEffect(() => setList(value), [value]);
  const dirty = JSON.stringify(list) !== JSON.stringify(value);
  const add = () => {
    const v = adding.trim();
    if (!v || list.some((x) => x.toLowerCase() === v.toLowerCase())) return;
    setList([...list, v]);
    setAdding("");
  };
  const move = (i: number, d: -1 | 1) => {
    const j = i + d;
    if (j < 0 || j >= list.length) return;
    const next = [...list];
    [next[i], next[j]] = [next[j], next[i]];
    setList(next);
  };
  return (
    <div data-testid={`list-${label}`}>
      <div className="text-sm font-medium text-gray-700">{label}</div>
      {hint && <div className="text-xs text-gray-500 mb-1">{hint}</div>}
      <ul className="border rounded-lg divide-y mt-1">
        {list.map((x, i) => (
          <li key={x} className="flex items-center gap-2 px-3 py-1.5 text-sm">
            <span className="flex-1">{x}</span>
            <button className="p-1 text-gray-500 hover:text-gray-900" onClick={() => move(i, -1)} aria-label={`Move ${x} up`}><ArrowUp className="w-4 h-4" /></button>
            <button className="p-1 text-gray-500 hover:text-gray-900" onClick={() => move(i, 1)} aria-label={`Move ${x} down`}><ArrowDown className="w-4 h-4" /></button>
            <button className="p-1 text-red-600 hover:text-red-800" onClick={() => setList(list.filter((_, j) => j !== i))} aria-label={`Remove ${x}`}><X className="w-4 h-4" /></button>
          </li>
        ))}
        {list.length === 0 && <li className="px-3 py-2 text-sm text-gray-500">Empty</li>}
      </ul>
      <div className="flex gap-2 mt-2">
        <input className={inputCls} placeholder="Add…" value={adding} onChange={(e) => setAdding(e.target.value)}
          onKeyDown={(e) => e.key === "Enter" && add()} aria-label={`Add to ${label}`} />
        <button className={btnSecondary} onClick={add} disabled={!adding.trim()}><Plus className="w-4 h-4" /> Add</button>
        <button className={btnPrimary} onClick={() => onSave(list)} disabled={!dirty}><Save className="w-4 h-4" /> Save</button>
      </div>
    </div>
  );
}
