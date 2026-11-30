import { useCallback, useEffect, useMemo, useState } from "react";
import { RotateCcw, Search } from "lucide-react";
import { toast } from "sonner";
import { api, errorMessage, formatDate, formatDateTime, manilaLocalToIso, type OpenLoan } from "../../lib/api";
import { btnPrimary, btnSecondary, Card, Empty, ErrorBox, Field, inputCls, Loading, Modal, PageHeader, toInt } from "../components/admin/ui";

export function LoansPage() {
  const [loans, setLoans] = useState<OpenLoan[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [overdueOnly, setOverdueOnly] = useState(false);
  const [returning, setReturning] = useState<OpenLoan | null>(null);

  const load = useCallback(async () => {
    try {
      setLoans(await api.listOpenLoans());
      setError(null);
    } catch (e) {
      setError(errorMessage(e));
    }
  }, []);
  useEffect(() => {
    load();
  }, [load]);

  const shown = useMemo(() => {
    const q = search.trim().toLowerCase();
    return (loans ?? []).filter((l) =>
      (!overdueOnly || l.is_overdue) &&
      (!q || [l.requester_name, l.ref_no, l.item_code, l.description, l.department ?? "", l.student_no ?? ""]
        .some((s) => s.toLowerCase().includes(q))));
  }, [loans, search, overdueOnly]);

  return (
    <div>
      <PageHeader title="Lent out" subtitle="Borrowable items that haven't all come back. Record returns here." />
      <Card className="p-3 mb-4 flex flex-col sm:flex-row gap-2 sm:items-center">
        <div className="relative sm:w-80">
          <Search className="w-4 h-4 absolute left-3 top-1/2 -translate-y-1/2 text-gray-400" />
          <input className={`${inputCls} pl-9`} placeholder="Search borrower, ref no, item" value={search}
            onChange={(e) => setSearch(e.target.value)} aria-label="Search loans" />
        </div>
        <label className="flex items-center gap-2 text-sm text-gray-700 px-2">
          <input type="checkbox" checked={overdueOnly} onChange={(e) => setOverdueOnly(e.target.checked)} /> Overdue only
        </label>
      </Card>

      {error && <div className="mb-4"><ErrorBox message={error} onRetry={load} /></div>}
      {!loans ? <Loading /> : shown.length === 0 ? (
        <Card><Empty>{loans.length === 0 ? "Nothing is lent out right now." : "No loans match."}</Empty></Card>
      ) : (
        <Card className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="bg-gray-50 text-gray-600">
              <tr>
                <th className="text-left font-medium px-4 py-2">Borrower</th>
                <th className="text-left font-medium px-3 py-2">Item</th>
                <th className="text-right font-medium px-3 py-2">Out</th>
                <th className="text-left font-medium px-3 py-2">Since</th>
                <th className="text-left font-medium px-3 py-2">Due back</th>
                <th className="px-4 py-2"></th>
              </tr>
            </thead>
            <tbody className="divide-y">
              {shown.map((l) => (
                <tr key={l.request_item_id} className={l.is_overdue ? "bg-red-50" : ""} data-testid={`loan-${l.ref_no}-${l.item_code}`}>
                  <td className="px-4 py-2">
                    <div className="font-medium">{l.requester_name}</div>
                    <div className="text-xs text-gray-500">{l.ref_no} · {l.student_no ?? l.contact_no ?? ""} {l.department ? `· ${l.department}` : ""}</div>
                  </td>
                  <td className="px-3 py-2"><span className="font-mono text-xs text-gray-500 mr-2">{l.item_code}</span>{l.description}</td>
                  <td className="px-3 py-2 text-right">
                    <strong>{l.qty_out}</strong>
                    {(l.qty_returned > 0 || l.qty_lost > 0) && (
                      <div className="text-xs text-gray-500">of {l.qty_lent}{l.qty_returned ? `, ${l.qty_returned} back` : ""}{l.qty_lost ? `, ${l.qty_lost} lost` : ""}</div>
                    )}
                  </td>
                  <td className="px-3 py-2 whitespace-nowrap">{formatDateTime(l.issued_at)}</td>
                  <td className="px-3 py-2 whitespace-nowrap">
                    {l.due_back ? <span className={l.is_overdue ? "text-red-700 font-semibold" : ""}>{formatDate(l.due_back)}{l.is_overdue ? " (overdue)" : ""}</span> : "–"}
                  </td>
                  <td className="px-4 py-2 text-right">
                    <button className={btnSecondary} onClick={() => setReturning(l)}><RotateCcw className="w-4 h-4" /> Return</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </Card>
      )}
      {returning && <ReturnDialog loan={returning} onClose={() => setReturning(null)} onDone={() => { setReturning(null); load(); }} />}
    </div>
  );
}

function ReturnDialog({ loan, onClose, onDone }: { loan: OpenLoan; onClose: () => void; onDone: () => void }) {
  const [back, setBack] = useState(String(loan.qty_out));
  const [lost, setLost] = useState("0");
  const [note, setNote] = useState("");
  const [when, setWhen] = useState("");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const b = toInt(back) ?? -1;
  const l = toInt(lost) ?? -1;
  const valid = b >= 0 && l >= 0 && b + l > 0 && b + l <= loan.qty_out && (l === 0 || note.trim() !== "");

  const submit = async () => {
    setBusy(true);
    setErr(null);
    try {
      const res = await api.recordReturn(loan.request_item_id, b, l, note.trim() || null, when ? manilaLocalToIso(when) : undefined);
      toast.success(res.qty_out === 0 ? "All returned. Loan closed." : `Return recorded. ${res.qty_out} still out.`);
      onDone();
    } catch (e) {
      setErr(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Modal title={`Return: ${loan.item_code}`} onClose={onClose}
      footer={<>
        <button className={btnSecondary} onClick={onClose} disabled={busy}>Cancel</button>
        <button className={btnPrimary} onClick={submit} disabled={busy || !valid}>{busy ? "Saving…" : "Record return"}</button>
      </>}>
      {err && <div className="mb-3"><ErrorBox message={err} /></div>}
      <p className="text-sm text-gray-600 mb-3">{loan.requester_name} has <strong>{loan.qty_out}</strong> {loan.description} ({loan.ref_no}).</p>
      <div className="grid sm:grid-cols-2 gap-3">
        <Field label="Came back" hint="Goes back into stock."><input className={inputCls} inputMode="numeric" value={back} onChange={(e) => setBack(e.target.value)} /></Field>
        <Field label="Lost or damaged" hint="Stays out of stock."><input className={inputCls} inputMode="numeric" value={lost} onChange={(e) => setLost(e.target.value)} /></Field>
        <div className="sm:col-span-2">
          <Field label={l > 0 ? "Note (required for lost or damaged)" : "Note (optional)"}>
            <input className={inputCls} value={note} onChange={(e) => setNote(e.target.value)} />
          </Field>
        </div>
        <div className="sm:col-span-2">
          <Field label="Returned on" hint="Leave blank for now."><input type="datetime-local" className={inputCls} value={when} onChange={(e) => setWhen(e.target.value)} /></Field>
        </div>
      </div>
      {b + l > loan.qty_out && <p className="text-xs text-red-700 mt-2">That's more than the {loan.qty_out} still out.</p>}
    </Modal>
  );
}
