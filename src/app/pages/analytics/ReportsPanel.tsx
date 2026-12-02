// Printed reports (RIS, SSMI, procurement) and the monthly close.
// All numbers come from the stock ledger through the admin_report_* functions.
import { useEffect, useMemo, useState } from "react";
import { toast } from "sonner";
import { Download, Lock, LockOpen } from "lucide-react";
import {
  addDays, api, errorMessage, formatDateTime, manilaToday, monthEnd, monthLabel,
  type ReportFacility, type ReportPeriod, type Settings,
} from "../../../lib/api";
import { buildRisPdf } from "../../../lib/reports/ris";
import { buildSsmiPdf, ssmiRows } from "../../../lib/reports/ssmi";
import { buildProcurementPdf } from "../../../lib/reports/procurement";
import { Card, ErrorBox, Field, Loading, Modal, btnPrimary, btnSecondary, inputCls } from "../../components/admin/ui";
import { useLoad } from "./shared";

const WEEKS: [number, number][] = [[1, 8], [9, 15], [16, 22], [23, 31]];
const fileFacility = (f: ReportFacility) => (f === "ALL" ? "COMBINED" : f === "GYM-S" ? "GYM" : "JMS");

function periodOption(p: ReportPeriod) {
  return `${monthLabel(p.period)}${p.is_current ? " (to date)" : p.status === "closed" ? " (closed)" : ""}`;
}

export function ReportsPanel({ settings }: { settings: Settings | null }) {
  const periods = useLoad(() => api.listReportPeriods());
  const list = periods.data?.periods ?? [];
  const [busy, setBusy] = useState<string | null>(null);

  // RIS
  const [risFacility, setRisFacility] = useState<ReportFacility>("JMS");
  const [risMonth, setRisMonth] = useState("");
  const [risWeek, setRisWeek] = useState(1);
  const [risDay, setRisDay] = useState(manilaToday());
  // SSMI
  const [ssmiFacility, setSsmiFacility] = useState<"JMS" | "GYM-S">("JMS");
  const [ssmiMonth, setSsmiMonth] = useState("");
  const [ssmiFilter, setSsmiFilter] = useState<"normal" | "in-demand">("normal");

  useEffect(() => {
    if (list.length === 0) return;
    if (!list.some((p) => p.period === risMonth)) setRisMonth(list[0].period);
    if (!list.some((p) => p.period === ssmiMonth)) setSsmiMonth((list.find((p) => !p.is_current) ?? list[0]).period);
  }, [list, risMonth, ssmiMonth]);

  const run = async (label: string, fn: () => Promise<void>) => {
    setBusy(label);
    try {
      await fn();
    } catch (e) {
      toast.error(errorMessage(e));
    } finally {
      setBusy(null);
    }
  };

  const downloadWeeklyRis = () => run("ris-weekly", async () => {
    const [a, b] = WEEKS[risWeek - 1];
    const end = monthEnd(risMonth);
    const from = addDays(risMonth, a - 1);
    const to = risWeek === 4 ? end : addDays(risMonth, b - 1);
    const report = await api.reportRis(from, to, risFacility);
    if (report.lines.length === 0) throw new Error(`Nothing was issued in week ${risWeek} of ${monthLabel(risMonth)} (${risFacility === "ALL" ? "JMS + GYM-S" : risFacility}).`);
    const [year, month] = risMonth.split("-").map(Number);
    const lastDay = risWeek === 4 ? Number(end.slice(8)) : b;
    buildRisPdf({
      variant: "weekly", year, month, periodLabel: `Week ${risWeek} (${a}-${lastDay})`,
      lines: report.lines, signatories: settings?.signatories,
    }).save(`RIS_${fileFacility(risFacility)}_${monthLabel(risMonth).replace(" ", "_")}_week${risWeek}.pdf`);
    toast.success("RIS downloaded.");
  });

  const downloadDailyRis = () => run("ris-daily", async () => {
    const report = await api.reportRis(risDay, risDay, risFacility);
    if (report.lines.length === 0) throw new Error(`Nothing was issued on ${risDay} (${risFacility === "ALL" ? "JMS + GYM-S" : risFacility}).`);
    const [year, month] = risDay.split("-").map(Number);
    buildRisPdf({
      variant: "daily", year, month, periodLabel: `Date: ${risDay}`,
      lines: report.lines, signatories: settings?.signatories,
    }).save(`RIS_${fileFacility(risFacility)}_${risDay}.pdf`);
    toast.success("Daily RIS downloaded.");
  });

  const downloadProcurement = () => run("procurement", async () => {
    const s = await api.procurementSummary(30);
    const now = new Date();
    buildProcurementPdf({ rows: s.rows, days: s.days, generatedAt: now })
      .save(`Procurement_Summary_${monthLabel(manilaToday()).replace(" ", "_")}.pdf`);
    toast.success("Procurement summary downloaded.");
  });

  const downloadSsmi = () => run("ssmi", async () => {
    const report = await api.reportMonth(ssmiMonth, ssmiFacility);
    if (ssmiRows(report.rows, ssmiFilter).length === 0) {
      throw new Error(ssmiFilter === "in-demand"
        ? `Nothing was issued in ${monthLabel(ssmiMonth)}. Switch to Normal to print every item.`
        : `No items for ${monthLabel(ssmiMonth)}.`);
    }
    buildSsmiPdf({ facility: ssmiFacility, period: ssmiMonth, rows: report.rows, filter: ssmiFilter, signatories: settings?.signatories })
      .save(`SSMI_${fileFacility(ssmiFacility)}_${monthLabel(ssmiMonth).replace(" ", "_")}.pdf`);
    toast.success(report.is_closed ? "SSMI downloaded." : "SSMI downloaded. This month isn't closed yet, so its figures can still change.");
  });

  const monthOptions = list.map((p) => <option key={p.period} value={p.period}>{periodOption(p)}</option>);
  const noPeriods = periods.data && list.length === 0;

  return (
    <div className="space-y-6" data-testid="section-reports">
      <h2 className="text-xl font-semibold text-gray-900 flex items-center gap-2"><Download className="w-5 h-5" /> Reports</h2>
      {periods.error && <ErrorBox message={periods.error} onRetry={periods.reload} />}
      {!periods.data && !periods.error && <Loading />}
      {noPeriods && (
        <Card className="p-5 text-gray-700">Reports start after the cutover, which hasn't run yet.</Card>
      )}
      {list.length > 0 && (
        <div className="grid lg:grid-cols-2 gap-6">
          <Card className="p-5 space-y-4">
            <h3 className="font-semibold text-gray-900">Requisition and Issue Slip (RIS)</h3>
            <div className="grid grid-cols-2 gap-3">
              <div className="col-span-2">
                <Field label="Month">
                  <select className={inputCls} value={risMonth} onChange={(e) => setRisMonth(e.target.value)} data-testid="ris-month">{monthOptions}</select>
                </Field>
              </div>
              <Field label="Section">
                <select className={inputCls} value={risFacility} onChange={(e) => setRisFacility(e.target.value as ReportFacility)} data-testid="ris-facility">
                  <option value="JMS">JMS</option>
                  <option value="GYM-S">GYM-S</option>
                  <option value="ALL">JMS + GYM-S</option>
                </select>
              </Field>
              <Field label="Week">
                <select className={inputCls} value={risWeek} onChange={(e) => setRisWeek(Number(e.target.value))} data-testid="ris-week">
                  {WEEKS.map(([a, b], i) => <option key={i} value={i + 1}>Week {i + 1} ({a}-{i === 3 ? "end" : b})</option>)}
                </select>
              </Field>
            </div>
            <div className="flex flex-wrap items-end gap-3">
              <button className={btnPrimary} disabled={busy !== null} onClick={downloadWeeklyRis} data-testid="ris-weekly">
                {busy === "ris-weekly" ? "Preparing…" : "Download weekly RIS"}
              </button>
              <Field label="Day">
                <input type="date" className={inputCls} value={risDay} max={manilaToday()} onChange={(e) => setRisDay(e.target.value)} data-testid="ris-day" />
              </Field>
              <button className={btnSecondary} disabled={busy !== null || !risDay} onClick={downloadDailyRis} data-testid="ris-daily">
                {busy === "ris-daily" ? "Preparing…" : "Download daily RIS"}
              </button>
            </div>
            <p className="text-xs text-gray-500">
              Only issued requests appear. Requisition shows what was asked for; Issuance shows what was actually given.
            </p>
            <div className="border-t pt-4">
              <button className={btnSecondary} disabled={busy !== null} onClick={downloadProcurement} data-testid="procurement">
                {busy === "procurement" ? "Preparing…" : "Print procurement summary"}
              </button>
              <p className="text-xs text-gray-500 mt-1">Items at or below their critical level, plus items cut for lack of stock in the last 30 days.</p>
            </div>
          </Card>

          <Card className="p-5 space-y-4">
            <h3 className="font-semibold text-gray-900">Summary of Supplies and Materials Issued (SSMI)</h3>
            <div className="grid grid-cols-2 gap-3">
              <div className="col-span-2">
                <Field label="Month">
                  <select className={inputCls} value={ssmiMonth} onChange={(e) => setSsmiMonth(e.target.value)} data-testid="ssmi-month">{monthOptions}</select>
                </Field>
              </div>
              <Field label="Section">
                <select className={inputCls} value={ssmiFacility} onChange={(e) => setSsmiFacility(e.target.value as "JMS" | "GYM-S")} data-testid="ssmi-facility">
                  <option value="JMS">JMS</option>
                  <option value="GYM-S">GYM-S</option>
                </select>
              </Field>
              <Field label="Items">
                <select className={inputCls} value={ssmiFilter} onChange={(e) => setSsmiFilter(e.target.value as "normal" | "in-demand")} data-testid="ssmi-filter">
                  <option value="normal">Normal (every item)</option>
                  <option value="in-demand">In-demand (issued only)</option>
                </select>
              </Field>
            </div>
            <button className={btnPrimary} disabled={busy !== null || !ssmiMonth} onClick={downloadSsmi} data-testid="ssmi">
              {busy === "ssmi" ? "Preparing…" : "Download SSMI"}
            </button>
            <p className="text-xs text-gray-500">
              A closed month prints its stored figures. An open month is computed from the ledger and can still change.
            </p>
          </Card>
        </div>
      )}
      {list.length > 0 && <MonthClose periods={list} cutoverAt={periods.data?.cutover_at ?? null} onChanged={periods.reload} />}
    </div>
  );
}

// ---------------------------------------------------------------------------
function MonthClose({ periods, cutoverAt, onChanged }: { periods: ReportPeriod[]; cutoverAt: string | null; onChanged: () => void }) {
  const [closing, setClosing] = useState<ReportPeriod | null>(null);
  const [reopening, setReopening] = useState<ReportPeriod | null>(null);
  const [reason, setReason] = useState("");
  const [saving, setSaving] = useState(false);
  const rows = useMemo(() => periods, [periods]);

  const close = async () => {
    if (!closing) return;
    setSaving(true);
    try {
      const r = await api.closeMonth(closing.period);
      toast.success(`${monthLabel(r.period)} closed: ${r.items} items, ${r.issued_total} issued, ${r.deliveries} delivered.`);
      setClosing(null);
      onChanged();
    } catch (e) {
      toast.error(errorMessage(e));
    } finally {
      setSaving(false);
    }
  };
  const reopen = async () => {
    if (!reopening) return;
    setSaving(true);
    try {
      await api.reopenMonth(reopening.period, reason);
      toast.success(`${monthLabel(reopening.period)} reopened.`);
      setReopening(null);
      setReason("");
      onChanged();
    } catch (e) {
      toast.error(errorMessage(e));
    } finally {
      setSaving(false);
    }
  };

  return (
    <Card className="p-5" >
      <div data-testid="month-close">
        <h3 className="font-semibold text-gray-900 flex items-center gap-2"><Lock className="w-4 h-4" /> Monthly close</h3>
        <p className="text-sm text-gray-600 mt-1 mb-4">
          Closing a month stores its figures and locks it: nothing dated in that month (deliveries, past requests, returns)
          can be added until it is reopened. Close months in order, from the 1st of the next month.
          {cutoverAt && <> Reports start at the cutover, {formatDateTime(cutoverAt)}.</>}
        </p>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="text-left text-gray-600 border-b">
              <tr><th className="py-2 pr-3">Month</th><th className="py-2 px-3">Status</th><th className="py-2 px-3">Last reopened</th><th className="py-2 pl-3" /></tr>
            </thead>
            <tbody className="divide-y">
              {rows.map((p) => (
                <tr key={p.period} data-testid={`period-${p.period}`}>
                  <td className="py-2 pr-3 font-medium">{monthLabel(p.period)}</td>
                  <td className="py-2 px-3">
                    {p.is_current ? <span className="text-gray-500">This month</span>
                      : p.status === "closed" ? <span className="text-green-700">Closed {formatDateTime(p.closed_at)}</span>
                      : <span className="text-amber-700">Open</span>}
                  </td>
                  <td className="py-2 px-3 text-gray-600">{p.reopened_at ? `${formatDateTime(p.reopened_at)}: ${p.reopen_reason}` : ""}</td>
                  <td className="py-2 pl-3 text-right">
                    {p.can_close && (
                      <button className={btnSecondary} onClick={() => setClosing(p)} data-testid={`close-${p.period}`}>
                        <Lock className="w-4 h-4" /> Close
                      </button>
                    )}
                    {p.can_reopen && (
                      <button className={btnSecondary} onClick={() => setReopening(p)} data-testid={`reopen-${p.period}`}>
                        <LockOpen className="w-4 h-4" /> Reopen
                      </button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      {closing && (
        <Modal title={`Close ${monthLabel(closing.period)}?`} onClose={() => setClosing(null)}
          footer={<>
            <button className={btnSecondary} onClick={() => setClosing(null)}>Cancel</button>
            <button className={btnPrimary} disabled={saving} onClick={close} data-testid="confirm-close">{saving ? "Closing…" : "Close month"}</button>
          </>}>
          <p className="text-sm text-gray-700">
            This stores every item's figures for {monthLabel(closing.period)} (opening, deliveries, issued per week, returns,
            adjustments, closing) and locks the month. Enter any late paper slips or deliveries for this month first.
          </p>
        </Modal>
      )}
      {reopening && (
        <Modal title={`Reopen ${monthLabel(reopening.period)}?`} onClose={() => setReopening(null)}
          footer={<>
            <button className={btnSecondary} onClick={() => setReopening(null)}>Cancel</button>
            <button className={btnPrimary} disabled={saving || !reason.trim()} onClick={reopen} data-testid="confirm-reopen">{saving ? "Reopening…" : "Reopen month"}</button>
          </>}>
          <div className="space-y-3">
            <p className="text-sm text-gray-700">
              Its stored figures are removed until you close it again. Any SSMI already printed for this month may change.
            </p>
            <Field label="Reason (required)">
              <input className={inputCls} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="e.g. late delivery slip found" data-testid="reopen-reason" />
            </Field>
          </div>
        </Modal>
      )}
    </Card>
  );
}
