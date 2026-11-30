import { useCallback, useEffect, useMemo, useState } from "react";
import { useSearchParams } from "react-router";
import { Archive, ArchiveRestore, ClipboardCheck, History, Pencil, Plus, Search, SlidersHorizontal, Truck } from "lucide-react";
import { toast } from "sonner";
import {
  api,
  errorMessage,
  formatDateTime,
  manilaLocalToIso,
  MOVEMENT_LABEL,
  type Facility,
  type Item,
  type ItemInput,
  type ItemType,
  type Movement,
  type Unit,
} from "../../lib/api";
import {
  btnDanger,
  btnPrimary,
  btnSecondary,
  Card,
  Empty,
  ErrorBox,
  Field,
  inputCls,
  Loading,
  Modal,
  PageHeader,
  toInt,
} from "../components/admin/ui";

type Dialog =
  | { kind: "edit"; item: Item | null }
  | { kind: "delivery"; item: Item }
  | { kind: "adjust"; item: Item }
  | { kind: "count"; item: Item }
  | { kind: "history"; item: Item }
  | { kind: "archive"; item: Item };

export function InventoryPage() {
  const [params, setParams] = useSearchParams();
  const [items, setItems] = useState<Item[] | null>(null);
  const [units, setUnits] = useState<Unit[]>([]);
  const [facilities, setFacilities] = useState<Facility[]>([]);
  const [error, setError] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [section, setSection] = useState("all");
  const [type, setType] = useState<"all" | ItemType>("all");
  const lowOnly = params.get("filter") === "low";
  const showArchived = params.get("archived") === "1";
  const [dialog, setDialog] = useState<Dialog | null>(null);

  const load = useCallback(async () => {
    try {
      const [it, un, fa] = await Promise.all([api.listItems(showArchived), api.listUnits(), api.listFacilities()]);
      setItems(it);
      setUnits(un);
      setFacilities(fa);
      setError(null);
    } catch (e) {
      setError(errorMessage(e));
    }
  }, [showArchived]);

  useEffect(() => {
    load();
  }, [load]);

  const toggleParam = (key: string, value: string, on: boolean) => {
    const next = new URLSearchParams(params);
    if (on) next.set(key, value);
    else next.delete(key);
    setParams(next, { replace: true });
  };

  const shown = useMemo(() => {
    if (!items) return [];
    const q = search.trim().toLowerCase();
    return items.filter((i) => {
      if (q && !i.item_code.toLowerCase().includes(q) && !i.description.toLowerCase().includes(q)) return false;
      if (section === "none" ? i.facility_id !== null : section !== "all" && i.facility_id !== section) return false;
      if (type !== "all" && i.item_type !== type) return false;
      if (lowOnly && !(i.stock_threshold != null && i.on_hand <= i.stock_threshold)) return false;
      return true;
    });
  }, [items, search, section, type, lowOnly]);

  const close = () => setDialog(null);
  const done = () => {
    close();
    load();
  };

  return (
    <div>
      <PageHeader
        title="Inventory"
        subtitle="Stock only changes through deliveries, issues, returns and adjustments, and each one is recorded."
        actions={
          <button className={btnPrimary} onClick={() => setDialog({ kind: "edit", item: null })}>
            <Plus className="w-4 h-4" /> Add item
          </button>
        }
      />

      <Card className="p-3 mb-4">
        <div className="flex flex-col lg:flex-row gap-2 lg:items-center">
          <div className="relative lg:w-80">
            <Search className="w-4 h-4 absolute left-3 top-1/2 -translate-y-1/2 text-gray-400" />
            <input className={`${inputCls} pl-9`} placeholder="Search code or description" value={search}
              onChange={(e) => setSearch(e.target.value)} aria-label="Search items" />
          </div>
          <select className={`${inputCls} lg:w-56`} value={section} onChange={(e) => setSection(e.target.value)} aria-label="Section">
            <option value="all">All sections</option>
            {facilities.map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}
            <option value="none">No section</option>
          </select>
          <select className={`${inputCls} lg:w-44`} value={type} onChange={(e) => setType(e.target.value as "all" | ItemType)} aria-label="Type">
            <option value="all">All types</option>
            <option value="consumable">Consumable</option>
            <option value="borrowable">Borrowable</option>
          </select>
          <label className="flex items-center gap-2 text-sm text-gray-700 px-2">
            <input type="checkbox" checked={lowOnly} onChange={(e) => toggleParam("filter", "low", e.target.checked)} /> Low stock only
          </label>
          <label className="flex items-center gap-2 text-sm text-gray-700 px-2">
            <input type="checkbox" checked={showArchived} onChange={(e) => toggleParam("archived", "1", e.target.checked)} /> Show archived
          </label>
        </div>
      </Card>

      {error && <div className="mb-4"><ErrorBox message={error} onRetry={load} /></div>}
      {!items ? (
        <Loading />
      ) : shown.length === 0 ? (
        <Card><Empty>No items match.</Empty></Card>
      ) : (
        <Card className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="bg-gray-50 text-gray-600">
              <tr>
                <th className="text-left font-medium px-4 py-2">Code</th>
                <th className="text-left font-medium px-3 py-2">Description</th>
                <th className="text-left font-medium px-3 py-2">Section</th>
                <th className="text-left font-medium px-3 py-2">Type</th>
                <th className="text-right font-medium px-3 py-2">On hand</th>
                <th className="text-right font-medium px-3 py-2">Reorder at</th>
                <th className="text-right font-medium px-3 py-2">Unit cost</th>
                <th className="text-right font-medium px-4 py-2">Actions</th>
              </tr>
            </thead>
            <tbody className="divide-y">
              {shown.map((i) => {
                const low = i.stock_threshold != null && i.on_hand <= i.stock_threshold;
                const critical = i.critical_stock != null && i.on_hand <= i.critical_stock;
                return (
                  <tr key={i.id} className={i.is_active ? "" : "bg-gray-50 text-gray-500"} data-testid={`item-${i.item_code}`}>
                    <td className="px-4 py-2 font-mono text-xs whitespace-nowrap">{i.item_code}</td>
                    <td className="px-3 py-2">
                      {i.description}
                      {!i.is_active && <span className="ml-2 text-xs px-1.5 rounded bg-gray-200">archived</span>}
                      {i.office_staff_may_request && <span className="ml-2 text-xs text-gray-500" title="Office staff may request this">· office staff</span>}
                    </td>
                    <td className="px-3 py-2 whitespace-nowrap">{i.facility_code ?? <span className="text-amber-700">none</span>}</td>
                    <td className="px-3 py-2 capitalize">{i.item_type}</td>
                    <td className="px-3 py-2 text-right whitespace-nowrap">
                      <span className={`font-semibold ${critical ? "text-red-700" : low ? "text-amber-700" : "text-gray-900"}`} data-testid={`onhand-${i.item_code}`}>
                        {i.on_hand}
                      </span>{" "}
                      <span className="text-gray-500">{i.unit_name ?? ""}</span>
                      {i.qty_out_on_loan > 0 && <div className="text-xs text-blue-700">+{i.qty_out_on_loan} lent out</div>}
                    </td>
                    <td className="px-3 py-2 text-right">{i.stock_threshold ?? "–"}</td>
                    <td className="px-3 py-2 text-right whitespace-nowrap">{i.unit_cost != null ? `₱${Number(i.unit_cost).toFixed(2)}` : "–"}</td>
                    <td className="px-4 py-2">
                      <div className="flex justify-end gap-1">
                        <IconBtn label="Edit" onClick={() => setDialog({ kind: "edit", item: i })}><Pencil className="w-4 h-4" /></IconBtn>
                        {i.is_active && <IconBtn label="Record delivery" onClick={() => setDialog({ kind: "delivery", item: i })}><Truck className="w-4 h-4" /></IconBtn>}
                        {i.is_active && <IconBtn label="Adjust" onClick={() => setDialog({ kind: "adjust", item: i })}><SlidersHorizontal className="w-4 h-4" /></IconBtn>}
                        {i.is_active && <IconBtn label="Stock count" onClick={() => setDialog({ kind: "count", item: i })}><ClipboardCheck className="w-4 h-4" /></IconBtn>}
                        <IconBtn label="History" onClick={() => setDialog({ kind: "history", item: i })}><History className="w-4 h-4" /></IconBtn>
                        {i.is_active ? (
                          <IconBtn label="Archive" onClick={() => setDialog({ kind: "archive", item: i })}><Archive className="w-4 h-4" /></IconBtn>
                        ) : (
                          <IconBtn label="Restore" onClick={async () => {
                            try { await api.restoreItem(i.id); toast.success(`${i.item_code} restored.`); load(); }
                            catch (e) { toast.error(errorMessage(e)); }
                          }}><ArchiveRestore className="w-4 h-4" /></IconBtn>
                        )}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          <div className="px-4 py-2 text-xs text-gray-500 border-t">{shown.length} of {items.length} items</div>
        </Card>
      )}

      {dialog?.kind === "edit" && (
        <ItemDialog item={dialog.item} units={units} facilities={facilities} onClose={close} onDone={done}
          onUnitAdded={(u) => setUnits((list) => [...list, u].sort((a, b) => a.name.localeCompare(b.name)))} />
      )}
      {dialog?.kind === "delivery" && <DeliveryDialog item={dialog.item} onClose={close} onDone={done} />}
      {dialog?.kind === "adjust" && <AdjustDialog item={dialog.item} onClose={close} onDone={done} />}
      {dialog?.kind === "count" && <CountDialog item={dialog.item} onClose={close} onDone={done} />}
      {dialog?.kind === "history" && <HistoryDialog item={dialog.item} onClose={close} />}
      {dialog?.kind === "archive" && <ArchiveDialog item={dialog.item} onClose={close} onDone={done} />}
    </div>
  );
}

function IconBtn({ label, onClick, children }: { label: string; onClick: () => void; children: React.ReactNode }) {
  return (
    <button onClick={onClick} title={label} aria-label={label} className="p-1.5 rounded-md text-gray-600 hover:bg-gray-100 hover:text-[#3776A0]">
      {children}
    </button>
  );
}

/** Shared submit/busy/error handling for the small dialogs. */
function useAction(onDone: () => void) {
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const run = async (fn: () => Promise<string>) => {
    setBusy(true);
    setErr(null);
    try {
      toast.success(await fn());
      onDone();
    } catch (e) {
      setErr(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };
  return { busy, err, run };
}

// ---------------------------------------------------------------------------
function ItemDialog({ item, units, facilities, onClose, onDone, onUnitAdded }: {
  item: Item | null; units: Unit[]; facilities: Facility[];
  onClose: () => void; onDone: () => void; onUnitAdded: (u: Unit) => void;
}) {
  const [f, setF] = useState({
    item_code: item?.item_code ?? "",
    description: item?.description ?? "",
    unit_id: item?.unit_id ?? "",
    facility_id: item ? item.facility_id ?? "" : facilities[0]?.id ?? "",
    item_type: (item?.item_type ?? "consumable") as ItemType,
    unit_cost: item?.unit_cost != null ? String(item.unit_cost) : "",
    critical_stock: item?.critical_stock != null ? String(item.critical_stock) : "",
    stock_threshold: item?.stock_threshold != null ? String(item.stock_threshold) : "",
    office_staff_may_request: item?.office_staff_may_request ?? false,
    initial_count: "",
  });
  const [newUnit, setNewUnit] = useState<string | null>(null);
  const { busy, err, run } = useAction(onDone);
  const set = (patch: Partial<typeof f>) => setF((s) => ({ ...s, ...patch }));

  const cost = f.unit_cost.trim() === "" ? null : Number(f.unit_cost);
  const crit = f.critical_stock.trim() === "" ? null : toInt(f.critical_stock);
  const thr = f.stock_threshold.trim() === "" ? null : toInt(f.stock_threshold);
  const init = f.initial_count.trim() === "" ? null : toInt(f.initial_count);
  const invalid =
    !f.item_code.trim() || !f.description.trim() ||
    (cost !== null && (Number.isNaN(cost) || cost < 0)) ||
    (f.critical_stock.trim() !== "" && (crit === null || crit < 0)) ||
    (f.stock_threshold.trim() !== "" && (thr === null || thr < 0)) ||
    (f.initial_count.trim() !== "" && (init === null || init < 0));

  const save = () =>
    run(async () => {
      const input: ItemInput = {
        item_code: f.item_code.trim(),
        description: f.description.trim(),
        unit_id: f.unit_id || null,
        facility_id: f.facility_id || null,
        item_type: f.item_type,
        unit_cost: cost,
        critical_stock: crit,
        stock_threshold: thr,
        office_staff_may_request: f.office_staff_may_request,
        initial_count: init,
      };
      await api.saveItem(item?.id ?? null, input);
      return item ? `${input.item_code} saved.` : `${input.item_code} added.`;
    });

  const addUnit = async () => {
    if (!newUnit?.trim()) return;
    try {
      const id = await api.addUnit(newUnit.trim());
      onUnitAdded({ id, name: newUnit.trim() });
      set({ unit_id: id });
      setNewUnit(null);
    } catch (e) {
      toast.error(errorMessage(e));
    }
  };

  return (
    <Modal
      title={item ? `Edit ${item.item_code}` : "Add item"}
      onClose={onClose}
      footer={
        <>
          <button className={btnSecondary} onClick={onClose} disabled={busy}>Cancel</button>
          <button className={btnPrimary} onClick={save} disabled={busy || invalid}>{busy ? "Saving…" : "Save"}</button>
        </>
      }
    >
      {err && <div className="mb-3"><ErrorBox message={err} /></div>}
      <div className="grid sm:grid-cols-2 gap-3">
        <Field label="Item code">
          <input className={inputCls} value={f.item_code} onChange={(e) => set({ item_code: e.target.value.toUpperCase() })} />
        </Field>
        <Field label="Section">
          <select className={inputCls} value={f.facility_id} onChange={(e) => set({ facility_id: e.target.value })}>
            {facilities.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
            <option value="">No section (not requestable)</option>
          </select>
        </Field>
        <div className="sm:col-span-2">
          <Field label="Description">
            <input className={inputCls} value={f.description} onChange={(e) => set({ description: e.target.value })} />
          </Field>
        </div>
        <Field label="Unit">
          {newUnit === null ? (
            <div className="flex gap-2">
              <select className={inputCls} value={f.unit_id} onChange={(e) => set({ unit_id: e.target.value })}>
                <option value="">None</option>
                {units.map((u) => <option key={u.id} value={u.id}>{u.name}</option>)}
              </select>
              <button type="button" className={btnSecondary} onClick={() => setNewUnit("")} title="Add a unit">+</button>
            </div>
          ) : (
            <div className="flex gap-2">
              <input className={inputCls} placeholder="New unit, e.g. ream" value={newUnit} onChange={(e) => setNewUnit(e.target.value)} autoFocus />
              <button type="button" className={btnPrimary} onClick={addUnit}>Add</button>
              <button type="button" className={btnSecondary} onClick={() => setNewUnit(null)}>×</button>
            </div>
          )}
        </Field>
        <Field label="Type" hint={item && item.qty_out_on_loan > 0 ? "Can't change while some are lent out." : undefined}>
          <select className={inputCls} value={f.item_type} onChange={(e) => set({ item_type: e.target.value as ItemType })}
            disabled={!!item && item.qty_out_on_loan > 0}>
            <option value="consumable">Consumable (used up)</option>
            <option value="borrowable">Borrowable (comes back)</option>
          </select>
        </Field>
        <Field label="Unit cost (₱)">
          <input className={inputCls} inputMode="decimal" value={f.unit_cost} onChange={(e) => set({ unit_cost: e.target.value })} />
        </Field>
        <Field label="Reorder at" hint="Shown as low stock at or below this.">
          <input className={inputCls} inputMode="numeric" value={f.stock_threshold} onChange={(e) => set({ stock_threshold: e.target.value })} />
        </Field>
        <Field label="Critical at">
          <input className={inputCls} inputMode="numeric" value={f.critical_stock} onChange={(e) => set({ critical_stock: e.target.value })} />
        </Field>
        {!item && (
          <Field label="Starting count" hint="What's on the shelf now. Recorded as the opening balance.">
            <input className={inputCls} inputMode="numeric" value={f.initial_count} onChange={(e) => set({ initial_count: e.target.value })} />
          </Field>
        )}
        <label className="sm:col-span-2 flex items-center gap-2 text-sm text-gray-700">
          <input type="checkbox" checked={f.office_staff_may_request} onChange={(e) => set({ office_staff_may_request: e.target.checked })} />
          Office staff may request this (not only the full-access departments)
        </label>
      </div>
      {item && <p className="text-xs text-gray-500 mt-3">Stock on hand isn't edited here. Use Delivery, Adjust or Stock count so the change is recorded.</p>}
    </Modal>
  );
}

function DeliveryDialog({ item, onClose, onDone }: { item: Item; onClose: () => void; onDone: () => void }) {
  const [qty, setQty] = useState("");
  const [when, setWhen] = useState("");
  const [note, setNote] = useState("");
  const { busy, err, run } = useAction(onDone);
  const q = toInt(qty);
  return (
    <Modal title={`Delivery: ${item.item_code}`} onClose={onClose}
      footer={<>
        <button className={btnSecondary} onClick={onClose} disabled={busy}>Cancel</button>
        <button className={btnPrimary} disabled={busy || !q || q <= 0}
          onClick={() => run(async () => {
            const after = await api.recordDelivery(item.id, q!, when ? manilaLocalToIso(when) : null, note.trim() || null);
            return `Delivery recorded. ${item.item_code} now ${after}.`;
          })}>{busy ? "Saving…" : "Record delivery"}</button>
      </>}>
      {err && <div className="mb-3"><ErrorBox message={err} /></div>}
      <p className="text-sm text-gray-600 mb-3">{item.description}. On hand now: <strong>{item.on_hand}</strong> {item.unit_name ?? ""}</p>
      <div className="grid gap-3">
        <Field label="Quantity received"><input className={inputCls} inputMode="numeric" value={qty} onChange={(e) => setQty(e.target.value)} autoFocus /></Field>
        <Field label="Received on" hint="Leave blank for now. Can be in the past, not the future.">
          <input type="datetime-local" className={inputCls} value={when} onChange={(e) => setWhen(e.target.value)} />
        </Field>
        <Field label="Note (optional)" hint="e.g. supplier or DR number"><input className={inputCls} value={note} onChange={(e) => setNote(e.target.value)} /></Field>
      </div>
    </Modal>
  );
}

function AdjustDialog({ item, onClose, onDone }: { item: Item; onClose: () => void; onDone: () => void }) {
  const [dir, setDir] = useState<"remove" | "add">("remove");
  const [qty, setQty] = useState("");
  const [reason, setReason] = useState("");
  const { busy, err, run } = useAction(onDone);
  const q = toInt(qty);
  const change = q ? (dir === "remove" ? -q : q) : 0;
  return (
    <Modal title={`Adjust: ${item.item_code}`} onClose={onClose}
      footer={<>
        <button className={btnSecondary} onClick={onClose} disabled={busy}>Cancel</button>
        <button className={btnPrimary} disabled={busy || !q || q <= 0 || !reason.trim() || item.on_hand + change < 0}
          onClick={() => run(async () => {
            const after = await api.adjustStock(item.id, change, reason.trim());
            return `Adjusted. ${item.item_code} now ${after}.`;
          })}>{busy ? "Saving…" : "Save adjustment"}</button>
      </>}>
      {err && <div className="mb-3"><ErrorBox message={err} /></div>}
      <p className="text-sm text-gray-600 mb-3">For damage, loss, or a correction. On hand now: <strong>{item.on_hand}</strong></p>
      <div className="grid gap-3">
        <div className="flex gap-2">
          <button className={dir === "remove" ? btnPrimary : btnSecondary} onClick={() => setDir("remove")}>Remove</button>
          <button className={dir === "add" ? btnPrimary : btnSecondary} onClick={() => setDir("add")}>Add</button>
        </div>
        <Field label="Quantity"><input className={inputCls} inputMode="numeric" value={qty} onChange={(e) => setQty(e.target.value)} autoFocus /></Field>
        <Field label="Reason (required)"><input className={inputCls} value={reason} onChange={(e) => setReason(e.target.value)} /></Field>
        {q ? <p className="text-sm">New on hand: <strong className={item.on_hand + change < 0 ? "text-red-700" : ""}>{item.on_hand + change}</strong></p> : null}
      </div>
    </Modal>
  );
}

function CountDialog({ item, onClose, onDone }: { item: Item; onClose: () => void; onDone: () => void }) {
  const [counted, setCounted] = useState("");
  const [reason, setReason] = useState("Physical count");
  const { busy, err, run } = useAction(onDone);
  const c = toInt(counted);
  return (
    <Modal title={`Stock count: ${item.item_code}`} onClose={onClose}
      footer={<>
        <button className={btnSecondary} onClick={onClose} disabled={busy}>Cancel</button>
        <button className={btnPrimary} disabled={busy || c === null || c < 0 || !reason.trim()}
          onClick={() => run(async () => {
            const diff = c! - item.on_hand;
            const after = await api.setStockCount(item.id, c!, reason.trim());
            return diff === 0
              ? "Count matches. Nothing changed."
              : `Count saved (${diff > 0 ? "+" : ""}${diff}). ${item.item_code} now ${after}.`;
          })}>{busy ? "Saving…" : "Save count"}</button>
      </>}>
      {err && <div className="mb-3"><ErrorBox message={err} /></div>}
      <p className="text-sm text-gray-600 mb-3">
        Enter what's on the shelf. The difference from <strong>{item.on_hand}</strong> is recorded as an adjustment.
        {item.qty_out_on_loan > 0 && <> Don't count the {item.qty_out_on_loan} that are lent out.</>}
      </p>
      <div className="grid gap-3">
        <Field label="Counted"><input className={inputCls} inputMode="numeric" value={counted} onChange={(e) => setCounted(e.target.value)} autoFocus /></Field>
        <Field label="Reason (required)"><input className={inputCls} value={reason} onChange={(e) => setReason(e.target.value)} /></Field>
        {c !== null && c >= 0 && <p className="text-sm">Difference: <strong>{c - item.on_hand > 0 ? "+" : ""}{c - item.on_hand}</strong></p>}
      </div>
    </Modal>
  );
}

function HistoryDialog({ item, onClose }: { item: Item; onClose: () => void }) {
  const [rows, setRows] = useState<Movement[] | null>(null);
  const [err, setErr] = useState<string | null>(null);
  useEffect(() => {
    api.itemMovements(item.id, 200).then(setRows).catch((e) => setErr(errorMessage(e)));
  }, [item.id]);
  return (
    <Modal title={`History: ${item.item_code}`} onClose={onClose} wide>
      <p className="text-sm text-gray-600 mb-3">{item.description}. Every stock change, newest first. On hand now: <strong>{item.on_hand}</strong></p>
      {err && <ErrorBox message={err} />}
      {!rows && !err ? <Loading /> : rows && rows.length === 0 ? <Empty>No stock changes yet.</Empty> : rows && (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="bg-gray-50 text-gray-600">
              <tr>
                <th className="text-left font-medium px-3 py-2">When</th>
                <th className="text-left font-medium px-3 py-2">What</th>
                <th className="text-right font-medium px-3 py-2">Change</th>
                <th className="text-left font-medium px-3 py-2">Details</th>
              </tr>
            </thead>
            <tbody className="divide-y">
              {rows.map((m) => (
                <tr key={m.id}>
                  <td className="px-3 py-2 whitespace-nowrap">{formatDateTime(m.occurred_at)}</td>
                  <td className="px-3 py-2">{MOVEMENT_LABEL[m.kind]}</td>
                  <td className={`px-3 py-2 text-right font-semibold ${m.qty_change < 0 ? "text-red-700" : "text-green-700"}`}>
                    {m.qty_change > 0 ? "+" : ""}{m.qty_change}
                  </td>
                  <td className="px-3 py-2 text-gray-600">
                    {m.ref_no && <span className="mr-2">{m.ref_no} · {m.requester_name}</span>}
                    {m.reason}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Modal>
  );
}

function ArchiveDialog({ item, onClose, onDone }: { item: Item; onClose: () => void; onDone: () => void }) {
  const { busy, err, run } = useAction(onDone);
  return (
    <Modal title={`Archive ${item.item_code}?`} onClose={onClose}
      footer={<>
        <button className={btnSecondary} onClick={onClose} disabled={busy}>Cancel</button>
        <button className={btnDanger} disabled={busy} onClick={() => run(async () => {
          await api.archiveItem(item.id);
          return `${item.item_code} archived.`;
        })}>{busy ? "Archiving…" : "Archive"}</button>
      </>}>
      {err && <div className="mb-3"><ErrorBox message={err} /></div>}
      <p className="text-sm text-gray-700">
        {item.description} will disappear from the request page and can't be issued. Its history stays, and you can restore it any time.
      </p>
    </Modal>
  );
}
