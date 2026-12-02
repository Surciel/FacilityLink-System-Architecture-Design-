// What left the storeroom over time, and how fast stock is being used.
import { useMemo, useState } from "react";
import {
  Bar, CartesianGrid, ComposedChart, Legend, Line, ResponsiveContainer, Tooltip, XAxis, YAxis,
} from "recharts";
import { api, formatDate, type Consumption } from "../../../lib/api";
import { buildForecast, buildProcurementRows } from "../../../lib/forecastUtils";
import { Empty } from "../../components/admin/ui";
import { Pager, Section, selectCls, shortMonth, useLoad } from "./shared";

// ---------------------------------------------------------------------------
export function IssueTrendSection() {
  const [months, setMonths] = useState<3 | 13>(13);
  const [filter, setFilter] = useState<"all" | "consumable" | "borrowable">("all");
  const state = useLoad(() => api.issueTrend(months), [months]);

  const chart = useMemo(() => {
    const pts = state.data ?? [];
    const rows: Record<string, number | string | null | boolean>[] = pts.map((p) => ({
      month: `${shortMonth(p.period)}${p.is_current ? " (now)" : ""}`,
      consumables: filter === "borrowable" ? null : p.consumables,
      borrowables: filter === "consumable" ? null : p.borrowables,
      forecast: null,
      history: p.before_cutover,
    }));
    // 3-month forecast of the shown total, from the months since the cutover
    const series = pts.filter((p) => !p.before_cutover).map((p) =>
      (filter === "borrowable" ? 0 : p.consumables) + (filter === "consumable" ? 0 : p.borrowables));
    const f = buildForecast(series, 3);
    if (f && pts.length > 0) {
      const last = pts[pts.length - 1].period;
      const [y, m] = last.split("-").map(Number);
      f.bestPredicted.forEach((v, i) => {
        const d = new Date(Date.UTC(y, m + i, 1)).toISOString().slice(0, 10);
        rows.push({ month: `${shortMonth(d)} (forecast)`, consumables: null, borrowables: null, forecast: v, history: false });
      });
    }
    return rows;
  }, [state.data, filter]);
  const hasHistory = (state.data ?? []).some((p) => p.before_cutover);

  return (
    <Section
      title="Issued Over Time"
      subtitle="Quantities issued each month (stock ledger), with a three-month forecast."
      state={state}
      testId="section-issue-trend"
      actions={
        <>
          <select className={selectCls} value={months} onChange={(e) => setMonths(Number(e.target.value) as 3 | 13)}>
            <option value={3}>3 months</option>
            <option value={13}>13 months</option>
          </select>
          <select className={selectCls} value={filter} onChange={(e) => setFilter(e.target.value as typeof filter)}>
            <option value="all">All items</option>
            <option value="consumable">Consumables</option>
            <option value="borrowable">Borrowables</option>
          </select>
        </>
      }
    >
      {() => (
        <>
          <ResponsiveContainer width="100%" height={300}>
            <ComposedChart data={chart}>
              <CartesianGrid strokeDasharray="3 3" />
              <XAxis dataKey="month" tick={{ fontSize: 11 }} />
              <YAxis allowDecimals={false} />
              <Tooltip />
              <Legend />
              {filter !== "borrowable" && <Bar dataKey="consumables" name="Consumables" stackId="a" fill="#3b82f6" />}
              {filter !== "consumable" && <Bar dataKey="borrowables" name="Borrowables" stackId="a" fill="#10b981" />}
              <Line dataKey="forecast" name="Forecast" stroke="#8b5cf6" strokeDasharray="5 5" connectNulls dot />
            </ComposedChart>
          </ResponsiveContainer>
          {hasHistory && (
            <p className="text-xs text-gray-500 mt-2">
              Months before the cutover show only what was imported from the old system, so they are not complete.
            </p>
          )}
        </>
      )}
    </Section>
  );
}

// ---------------------------------------------------------------------------
export function ConsumptionSection() {
  const state = useLoad(() => api.consumption(30));
  const [page, setPage] = useState(1);
  return (
    <Section
      title="Stock Usage"
      subtitle="Consumables: how fast they are issued (last 30 days) and how long the stock lasts. Borrowables: how much is lent out right now."
      state={state}
      testId="section-usage"
    >
      {(d: Consumption) => {
        const used = d.consumables.filter((c) => c.issued > 0 || c.on_hand === 0);
        const plan = buildProcurementRows(used.map((c) => ({
          description: c.description, currentStock: c.on_hand, weeklyBurnRate: Number(c.weekly_rate),
        })));
        const pages = Math.max(1, Math.ceil(used.length / 10));
        const p = Math.min(page, pages);
        const lent = d.borrowables.filter((b) => b.owned > 0);
        return (
          <div className="grid xl:grid-cols-5 gap-6">
            <div className="xl:col-span-3 overflow-x-auto">
              <h3 className="font-medium text-gray-800 mb-2">Consumables</h3>
              {used.length === 0 ? <Empty>No consumables issued in the last 30 days.</Empty> : (
                <>
                  <table className="w-full text-sm">
                    <thead className="text-left text-gray-600 border-b">
                      <tr>
                        <th className="py-2 pr-3">Item</th>
                        <th className="py-2 px-2 text-right">On hand</th>
                        <th className="py-2 px-2 text-right">Issued</th>
                        <th className="py-2 px-2 text-right">Per week</th>
                        <th className="py-2 px-2 text-right">Weeks left</th>
                        <th className="py-2 px-2 text-right">Suggested order</th>
                        <th className="py-2 pl-2">Status</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y">
                      {used.slice((p - 1) * 10, p * 10).map((c, i) => {
                        const r = plan[(p - 1) * 10 + i];
                        return (
                          <tr key={c.item_id}>
                            <td className="py-2 pr-3">{c.description} <span className="text-gray-500">{c.item_code}</span></td>
                            <td className="py-2 px-2 text-right">{c.on_hand}</td>
                            <td className="py-2 px-2 text-right">{c.issued}</td>
                            <td className="py-2 px-2 text-right">{Number(c.weekly_rate).toFixed(1)}</td>
                            <td className="py-2 px-2 text-right">{c.weeks_left ?? "∞"}</td>
                            <td className="py-2 px-2 text-right">{r.suggestedOrder}</td>
                            <td className="py-2 pl-2">
                              <span className={`text-xs font-semibold px-2 py-0.5 rounded-full ${
                                r.status === "order" ? "bg-red-100 text-red-800" : r.status === "watch" ? "bg-amber-100 text-amber-800" : "bg-green-100 text-green-800"}`}>
                                {r.status === "order" ? "Order" : r.status === "watch" ? "Watch" : "OK"}
                              </span>
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                  <Pager page={p} pages={pages} onPage={setPage} />
                </>
              )}
            </div>
            <div className="xl:col-span-2 overflow-x-auto">
              <h3 className="font-medium text-gray-800 mb-2">Borrowables</h3>
              {lent.length === 0 ? <Empty>No borrowable stock recorded.</Empty> : (
                <table className="w-full text-sm">
                  <thead className="text-left text-gray-600 border-b">
                    <tr>
                      <th className="py-2 pr-3">Item</th>
                      <th className="py-2 px-2 text-right">Owned</th>
                      <th className="py-2 px-2 text-right">Lent out</th>
                      <th className="py-2 pl-2 text-right">In use</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y">
                    {lent.slice(0, 10).map((b) => (
                      <tr key={b.item_id}>
                        <td className="py-2 pr-3">{b.description} <span className="text-gray-500">{b.item_code}</span></td>
                        <td className="py-2 px-2 text-right">{b.owned}</td>
                        <td className="py-2 px-2 text-right">{b.qty_out}</td>
                        <td className="py-2 pl-2 text-right">{Number(b.utilization).toFixed(1)}%</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              )}
              <p className="text-xs text-gray-500 mt-2">Owned = on hand + lent out. As of {formatDate(new Date().toISOString())}.</p>
            </div>
          </div>
        );
      }}
    </Section>
  );
}
