import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useSearchParams } from "react-router";
import { Ban, Check, ChevronLeft, ChevronRight, RefreshCw, Search, XCircle } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "../../supabaseClient";
import {
  api,
  errorMessage,
  formatDate,
  formatDateTime,
  manilaToday,
  QTY_REASON_LABEL,
  type QtyReason,
  type RequestStatus,
  type SupplyRequest,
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
  StatusBadge,
  toInt,
} from "../components/admin/ui";
import { useAdmin } from "./AdminLayout";

const TABS: { key: RequestStatus | "all"; label: string }[] = [
  { key: "pending", label: "Pending" },
  { key: "issued", label: "Issued" },
  { key: "rejected", label: "Rejected" },
  { key: "cancelled", label: "Cancelled" },
  { key: "all", label: "All" },
];
const PAGE_SIZE = 20;

export function InboxPage() {
  const [params, setParams] = useSearchParams();
  const status = (TABS.find((t) => t.key === params.get("status"))?.key ?? "pending") as RequestStatus | "all";
  const query = params.get("q") ?? "";
  const sort = params.get("sort") === "oldest" ? "oldest" : "newest";
  const page = Math.max(1, parseInt(params.get("page") ?? "1", 10) || 1);

  const { refreshPending } = useAdmin();
  const [searchText, setSearchText] = useState(query);
  const [rows, setRows] = useState<SupplyRequest[] | null>(null);
  const [total, setTotal] = useState(0);
  const [error, setError] = useState<string | null>(null);
  const [newArrivals, setNewArrivals] = useState(0);
  const [approving, setApproving] = useState<SupplyRequest | null>(null);
  const [rejecting, setRejecting] = useState<SupplyRequest | null>(null);
  const [cancelling, setCancelling] = useState<SupplyRequest | null>(null);

  const setParam = (changes: Record<string, string | null>) => {
    const next = new URLSearchParams(params);
    for (const [k, v] of Object.entries(changes)) {
      if (v === null || v === "") next.delete(k);
      else next.set(k, v);
    }
    setParams(next, { replace: true });
  };

  const load = useCallback(async () => {
    try {
      const res = await api.listRequests({ status, search: query, sort, limit: PAGE_SIZE, offset: (page - 1) * PAGE_SIZE });
      setRows(res.rows);
      setTotal(res.total);
      setError(null);
      setNewArrivals(0);
    } catch (e) {
      setError(errorMessage(e));
    }
  }, [status, query, sort, page]);

  useEffect(() => {
    setRows(null);
    load();
  }, [load]);

  // Search box: wait until typing stops
  useEffect(() => {
    if (searchText === query) return;
    const t = setTimeout(() => setParam({ q: searchText.trim() || null, page: null }), 350);
    return () => clearTimeout(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [searchText]);

  // Realtime: refresh this page when requests change; announce new ones
  const loadRef = useRef(load);
  loadRef.current = load;
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const channel = supabase
      .channel("inbox-requests")
      .on("postgres_changes", { event: "*", schema: "public", table: "supply_requests" }, (payload) => {
        if (payload.eventType === "INSERT") {
          setNewArrivals((n) => n + 1);
          toast.info("New request received");
        }
        clearTimeout(timer);
        timer = setTimeout(() => loadRef.current(), 400);
      })
      .subscribe();
    return () => {
      clearTimeout(timer);
      supabase.removeChannel(channel);
    };
  }, []);

  const afterChange = () => {
    load();
    refreshPending();
  };

  const pages = Math.max(1, Math.ceil(total / PAGE_SIZE));
  const from = total === 0 ? 0 : (page - 1) * PAGE_SIZE + 1;
  const to = Math.min(total, page * PAGE_SIZE);

  return (
    <div>
      <PageHeader
        title="Inbox"
        subtitle="Approve and issue in one step. Stock is deducted when you issue."
        actions={
          <button className={btnSecondary} onClick={() => load()}>
            <RefreshCw className="w-4 h-4" /> Refresh
          </button>
        }
      />

      <Card className="p-3 mb-4">
        <div className="flex flex-col lg:flex-row gap-3 lg:items-center">
          <div className="flex flex-wrap gap-1" role="tablist">
            {TABS.map((t) => (
              <button
                key={t.key}
                role="tab"
                aria-selected={status === t.key}
                onClick={() => setParam({ status: t.key === "pending" ? null : t.key, page: null })}
                className={`px-3 py-1.5 rounded-lg text-sm font-medium ${
                  status === t.key ? "bg-[#4A89B0] text-white" : "text-gray-700 hover:bg-gray-100"
                }`}
              >
                {t.label}
              </button>
            ))}
          </div>
          <div className="flex-1 flex flex-col sm:flex-row gap-2 lg:justify-end">
            <div className="relative sm:w-80">
              <Search className="w-4 h-4 absolute left-3 top-1/2 -translate-y-1/2 text-gray-400" />
              <input
                className={`${inputCls} pl-9`}
                placeholder="Search name, ref no, item, department…"
                value={searchText}
                onChange={(e) => setSearchText(e.target.value)}
                aria-label="Search requests"
              />
            </div>
            <select
              className={`${inputCls} sm:w-40`}
              value={sort}
              onChange={(e) => setParam({ sort: e.target.value === "newest" ? null : e.target.value, page: null })}
              aria-label="Sort"
            >
              <option value="newest">Newest first</option>
              <option value="oldest">Oldest first</option>
            </select>
          </div>
        </div>
      </Card>

      {newArrivals > 0 && page > 1 && (
        <button className="w-full mb-4 text-sm py-2 rounded-lg bg-blue-50 text-blue-800" onClick={() => setParam({ page: null })}>
          {newArrivals} new request{newArrivals === 1 ? "" : "s"}. Go to the first page.
        </button>
      )}

      {error && <div className="mb-4"><ErrorBox message={error} onRetry={load} /></div>}
      {!rows ? (
        <Loading />
      ) : rows.length === 0 ? (
        <Card><Empty>{query ? "No requests match your search." : `No ${status === "all" ? "" : status + " "}requests.`}</Empty></Card>
      ) : (
        <div className="space-y-4">
          {rows.map((r) => (
            <RequestCard
              key={r.id}
              r={r}
              onApprove={() => setApproving(r)}
              onReject={() => setRejecting(r)}
              onCancel={() => setCancelling(r)}
            />
          ))}
        </div>
      )}

      {rows && total > 0 && (
        <div className="flex items-center justify-between mt-4 text-sm text-gray-600">
          <span data-testid="inbox-range">{from}–{to} of {total}</span>
          <div className="flex items-center gap-2">
            <button className={btnSecondary} disabled={page <= 1} onClick={() => setParam({ page: page - 1 > 1 ? String(page - 1) : null })}>
              <ChevronLeft className="w-4 h-4" /> Previous
            </button>
            <span>Page {page} of {pages}</span>
            <button className={btnSecondary} disabled={page >= pages} onClick={() => setParam({ page: String(page + 1) })}>
              Next <ChevronRight className="w-4 h-4" />
            </button>
          </div>
        </div>
      )}

      {approving && <ApproveDialog request={approving} onClose={() => setApproving(null)} onDone={afterChange} />}
      {rejecting && <RejectDialog request={rejecting} onClose={() => setRejecting(null)} onDone={afterChange} />}
      {cancelling && <CancelDialog request={cancelling} onClose={() => setCancelling(null)} onDone={afterChange} />}
    </div>
  );
}

function who(r: SupplyRequest) {
  const bits = [r.requester_type === "student" ? "Student" : "Faculty / staff"];
  if (r.student_no) bits.push(r.student_no);
  if (r.college) bits.push(r.college);
  if (r.department) bits.push(r.department);
  if (r.contact_no) bits.push(r.contact_no);
  return bits.join(" · ");
}

function RequestCard({ r, onApprove, onReject, onCancel }: {
  r: SupplyRequest; onApprove: () => void; onReject: () => void; onCancel: () => void;
}) {
  const shortStock = r.status === "pending" && r.items.some((l) => l.qty_requested > l.on_hand);
  return (
    <Card className="overflow-hidden" >
      <div className="px-5 py-4 flex flex-col md:flex-row md:items-start md:justify-between gap-3" data-testid={`request-${r.ref_no}`}>
        <div className="min-w-0">
          <div className="flex flex-wrap items-center gap-2">
            <h3 className="font-semibold text-gray-900">{r.requester_name}</h3>
            <StatusBadge status={r.status} />
            {r.is_backfill && <span className="text-xs px-2 py-0.5 rounded-full bg-purple-100 text-purple-800">Recorded later</span>}
          </div>
          <div className="text-sm text-gray-600 mt-0.5">{who(r)}</div>
          <div className="text-xs text-gray-500 mt-1">
            {r.ref_no} · {r.facility_code ?? "No section"} · requested {formatDateTime(r.requested_at)}
            {r.reviewed_at && r.status !== "pending" && <> · {r.status} {formatDateTime(r.reviewed_at)}</>}
          </div>
          {r.reject_reason && <div className="text-sm text-red-700 mt-1">Reason: {r.reject_reason}</div>}
          {r.cancel_reason && <div className="text-sm text-gray-700 mt-1">Reason: {r.cancel_reason}</div>}
          {r.backfill_reason && <div className="text-sm text-purple-800 mt-1">Why recorded later: {r.backfill_reason}</div>}
        </div>
        {r.status === "pending" && (
          <div className="flex flex-wrap gap-2 md:justify-end shrink-0">
            <button className={btnPrimary} onClick={onApprove}><Check className="w-4 h-4" /> Approve &amp; issue</button>
            <button className={btnSecondary} onClick={onReject}><XCircle className="w-4 h-4" /> Reject</button>
            <button className={btnSecondary} onClick={onCancel} title="For requests nobody came back for"><Ban className="w-4 h-4" /> Cancel</button>
          </div>
        )}
      </div>
      <div className="overflow-x-auto border-t">
        <table className="w-full text-sm">
          <thead className="bg-gray-50 text-gray-600">
            <tr>
              <th className="text-left font-medium px-5 py-2">Item</th>
              <th className="text-right font-medium px-3 py-2">Requested</th>
              {r.status === "pending" ? (
                <th className="text-right font-medium px-5 py-2">On hand</th>
              ) : (
                <th className="text-right font-medium px-5 py-2">Issued</th>
              )}
            </tr>
          </thead>
          <tbody className="divide-y">
            {r.items.map((l) => (
              <tr key={l.id}>
                <td className="px-5 py-2">
                  <span className="font-mono text-xs text-gray-500 mr-2">{l.item_code}</span>
                  {l.description}
                  {l.item_type === "borrowable" && <span className="ml-2 text-xs text-blue-700">(borrowed)</span>}
                  {l.qty_reason && (
                    <div className="text-xs text-gray-500">
                      {QTY_REASON_LABEL[l.qty_reason]}{l.qty_note ? `: ${l.qty_note}` : ""}
                    </div>
                  )}
                  {!l.qty_reason && l.qty_note && <div className="text-xs text-gray-500">{l.qty_note}</div>}
                  {l.due_back && <div className="text-xs text-gray-500">Due back {formatDate(l.due_back)}</div>}
                </td>
                <td className="px-3 py-2 text-right whitespace-nowrap">{l.qty_requested} {l.unit_name ?? ""}</td>
                {r.status === "pending" ? (
                  <td className={`px-5 py-2 text-right ${l.on_hand < l.qty_requested ? "text-red-700 font-semibold" : "text-gray-700"}`}>{l.on_hand}</td>
                ) : (
                  <td className="px-5 py-2 text-right">{l.qty_approved ?? "–"}</td>
                )}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {shortStock && (
        <div className="px-5 py-2 text-xs bg-amber-50 text-amber-800 border-t">Some items have less on hand than requested. You can issue fewer.</div>
      )}
    </Card>
  );
}

// ---------------------------------------------------------------------------
// Approve & issue
// ---------------------------------------------------------------------------
interface LineDraft {
  qty: string;
  reason: QtyReason | "";
  note: string;
  due: string;
}

function ApproveDialog({ request, onClose, onDone }: { request: SupplyRequest; onClose: () => void; onDone: () => void }) {
  const [lines, setLines] = useState<Record<string, LineDraft>>(() =>
    Object.fromEntries(
      request.items.map((l) => {
        const canGive = Math.max(0, Math.min(l.qty_requested, l.on_hand));
        return [l.id, {
          qty: String(l.is_active ? canGive : 0),
          reason: canGive < l.qty_requested && l.is_active ? "only_available" : "",
          note: !l.is_active ? "Item is archived" : "",
          due: "",
        }];
      }),
    ),
  );
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);

  const set = (id: string, patch: Partial<LineDraft>) => setLines((s) => ({ ...s, [id]: { ...s[id], ...patch } }));

  const problems = useMemo(() => {
    const out: Record<string, string> = {};
    for (const l of request.items) {
      const d = lines[l.id];
      const q = toInt(d.qty);
      if (q === null || q < 0) out[l.id] = "Enter 0 or more.";
      else if (q > l.on_hand) out[l.id] = `Only ${l.on_hand} on hand.`;
      else if (q > l.qty_requested && !d.note.trim()) out[l.id] = "More than requested: type a reason in the note.";
      else if (d.reason === "other" && !d.note.trim()) out[l.id] = "Type a note for Other.";
    }
    return out;
  }, [lines, request.items]);

  const totalToIssue = request.items.reduce((s, l) => s + Math.max(0, toInt(lines[l.id].qty) ?? 0), 0);
  const valid = Object.keys(problems).length === 0 && totalToIssue > 0;

  const submit = async () => {
    setBusy(true);
    setErr(null);
    try {
      await api.approveAndIssue(
        request.id,
        request.items.map((l) => {
          const d = lines[l.id];
          const q = toInt(d.qty) ?? 0;
          return {
            request_item_id: l.id,
            qty_approved: q,
            qty_reason: q !== l.qty_requested && d.reason ? d.reason : null,
            qty_note: d.note.trim() || null,
            due_back: l.item_type === "borrowable" && q > 0 && d.due ? d.due : null,
          };
        }),
      );
      toast.success(`${request.ref_no} issued. Stock updated.`);
      onDone();
      onClose();
    } catch (e) {
      setErr(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Modal
      title={`Approve & issue ${request.ref_no}`}
      onClose={onClose}
      wide
      footer={
        <>
          <button className={btnSecondary} onClick={onClose} disabled={busy}>Back</button>
          <button className={btnPrimary} onClick={submit} disabled={!valid || busy}>
            <Check className="w-4 h-4" /> {busy ? "Issuing…" : `Issue ${totalToIssue}`}
          </button>
        </>
      }
    >
      <p className="text-sm text-gray-600 mb-4">
        For <strong>{request.requester_name}</strong>. Set how many to hand over for each item (0 leaves it out). Stock is
        deducted as soon as you issue.
      </p>
      {err && <div className="mb-3"><ErrorBox message={err} /></div>}
      <div className="space-y-3">
        {request.items.map((l) => {
          const d = lines[l.id];
          const q = toInt(d.qty);
          const changed = q !== null && q !== l.qty_requested;
          return (
            <div key={l.id} className="border rounded-lg p-3" data-testid={`approve-line-${l.item_code}`}>
              <div className="flex flex-wrap items-baseline justify-between gap-2">
                <div>
                  <span className="font-mono text-xs text-gray-500 mr-2">{l.item_code}</span>
                  <span className="font-medium">{l.description}</span>
                  {l.item_type === "borrowable" && <span className="ml-2 text-xs text-blue-700">borrowed, comes back</span>}
                  {!l.is_active && <span className="ml-2 text-xs text-red-700">archived</span>}
                </div>
                <div className="text-sm text-gray-600">
                  Requested <strong>{l.qty_requested}</strong> · On hand <strong className={l.on_hand < l.qty_requested ? "text-red-700" : ""}>{l.on_hand}</strong> {l.unit_name ?? ""}
                </div>
              </div>
              <div className="grid sm:grid-cols-4 gap-3 mt-3">
                <Field label="Issue">
                  <input
                    className={inputCls}
                    inputMode="numeric"
                    value={d.qty}
                    onChange={(e) => set(l.id, { qty: e.target.value.replace(/[^\d]/g, "") })}
                    aria-label={`Quantity to issue for ${l.item_code}`}
                  />
                </Field>
                {changed && (
                  <Field label="Why a different amount">
                    <select className={inputCls} value={d.reason} onChange={(e) => set(l.id, { reason: e.target.value as QtyReason | "" })}>
                      <option value="">No reason given</option>
                      {(Object.keys(QTY_REASON_LABEL) as QtyReason[]).map((k) => (
                        <option key={k} value={k}>{QTY_REASON_LABEL[k]}</option>
                      ))}
                    </select>
                  </Field>
                )}
                {(changed || d.note) && (
                  <Field label="Note">
                    <input className={inputCls} value={d.note} onChange={(e) => set(l.id, { note: e.target.value })} />
                  </Field>
                )}
                {l.item_type === "borrowable" && (q ?? 0) > 0 && (
                  <Field label="Due back (optional)">
                    <input type="date" min={manilaToday()} className={inputCls} value={d.due} onChange={(e) => set(l.id, { due: e.target.value })} />
                  </Field>
                )}
              </div>
              {problems[l.id] && <div className="text-xs text-red-700 mt-2">{problems[l.id]}</div>}
            </div>
          );
        })}
      </div>
      {totalToIssue === 0 && <p className="text-sm text-amber-800 mt-3">Nothing to issue. Use Reject instead.</p>}
    </Modal>
  );
}

function RejectDialog({ request, onClose, onDone }: { request: SupplyRequest; onClose: () => void; onDone: () => void }) {
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const submit = async () => {
    setBusy(true);
    setErr(null);
    try {
      await api.rejectRequest(request.id, reason.trim());
      toast.success(`${request.ref_no} rejected.`);
      onDone();
      onClose();
    } catch (e) {
      setErr(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <Modal
      title={`Reject ${request.ref_no}`}
      onClose={onClose}
      footer={
        <>
          <button className={btnSecondary} onClick={onClose} disabled={busy}>Back</button>
          <button className={btnDanger} onClick={submit} disabled={busy || !reason.trim()}>{busy ? "Rejecting…" : "Reject request"}</button>
        </>
      }
    >
      {err && <div className="mb-3"><ErrorBox message={err} /></div>}
      <Field label="Reason (required)" hint="Kept with the request so anyone can see why later.">
        <textarea className={inputCls} rows={3} value={reason} onChange={(e) => setReason(e.target.value)} autoFocus />
      </Field>
    </Modal>
  );
}

function CancelDialog({ request, onClose, onDone }: { request: SupplyRequest; onClose: () => void; onDone: () => void }) {
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const submit = async () => {
    setBusy(true);
    setErr(null);
    try {
      await api.cancelRequest(request.id, reason.trim() || null);
      toast.success(`${request.ref_no} cancelled.`);
      onDone();
      onClose();
    } catch (e) {
      setErr(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <Modal
      title={`Cancel ${request.ref_no}`}
      onClose={onClose}
      footer={
        <>
          <button className={btnSecondary} onClick={onClose} disabled={busy}>Back</button>
          <button className={btnDanger} onClick={submit} disabled={busy}>{busy ? "Cancelling…" : "Cancel request"}</button>
        </>
      }
    >
      <p className="text-sm text-gray-600 mb-3">For a request nobody came back for. No stock moves.</p>
      {err && <div className="mb-3"><ErrorBox message={err} /></div>}
      <Field label="Reason (optional)">
        <input className={inputCls} value={reason} onChange={(e) => setReason(e.target.value)} />
      </Field>
    </Modal>
  );
}
