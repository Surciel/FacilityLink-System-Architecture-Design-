// What people ask for: top requested items, fast-moving items, departments.
// "Requested" = what requesters asked for (cancelled requests excluded).
// "Issued" = what actually left the storeroom (the stock ledger).
import { useMemo, useState } from "react";
import {
  Bar, BarChart, CartesianGrid, ComposedChart, Legend, ResponsiveContainer, Tooltip, XAxis, YAxis,
} from "recharts";
import { Package, AlertCircle } from "lucide-react";
import { api, type Settings } from "../../../lib/api";
import { Card, Empty, inputCls } from "../../components/admin/ui";
import { Pager, Section, selectCls, useLoad } from "./shared";

// ---------------------------------------------------------------------------
export function SummaryCards() {
  const s = useLoad(() => api.analyticsSummary());
  const cards = [
    { label: "Requests this week", value: s.data?.requests_this_week, icon: Package, tone: "bg-blue-600" },
    { label: "Items out of stock", value: s.data?.items_out_of_stock, icon: AlertCircle, tone: "bg-orange-600" },
  ];
  return (
    <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
      {cards.map((c) => {
        const Icon = c.icon;
        return (
          <div key={c.label} className={`${c.tone} rounded-xl p-5 text-white shadow-md`}>
            <Icon className="w-7 h-7 mb-2 opacity-80" />
            <div className="text-3xl font-bold" data-testid={`analytics-${c.label}`}>{c.value ?? "…"}</div>
            <div className="text-sm">{c.label}</div>
          </div>
        );
      })}
      {s.error && <Card className="p-3 text-sm text-red-700 sm:col-span-2">{s.error}</Card>}
    </div>
  );
}

// ---------------------------------------------------------------------------
export function ItemTrendSection() {
  const state = useLoad(() => api.topRequested());
  const [search, setSearch] = useState("");
  const [pageSize, setPageSize] = useState(5);
  const [page, setPage] = useState(1);

  const rows = useMemo(() => {
    const q = search.trim().toLowerCase();
    return (state.data ?? [])
      .filter((r) => r.this_month > 0)
      .filter((r) => !q || r.description.toLowerCase().includes(q) || r.item_code.toLowerCase().includes(q))
      .map((r) => {
        const isNew = r.last_month === 0;
        const trend = isNew ? 0 : Math.round(((r.this_month - r.last_month) / r.last_month) * 100);
        const predicted = trend > 0 ? Math.round(r.this_month * (1 + trend / 100)) : Math.round(r.this_month * 0.95);
        const advice = isNew ? "New request item this month"
          : trend > 0 ? (r.this_month >= 10 ? "Consider increasing stock" : "Demand rising, monitor inventory")
          : "Demand stable or decreasing";
        return { ...r, isNew, trend, predicted, advice };
      });
  }, [state.data, search]);
  const pages = Math.max(1, Math.ceil(rows.length / pageSize));
  const shown = rows.slice((Math.min(page, pages) - 1) * pageSize, Math.min(page, pages) * pageSize);

  return (
    <Section
      title="Item Trend Analysis"
      subtitle="Most requested items this month compared with last month (quantities requested)."
      state={state}
      testId="section-item-trend"
      actions={
        <>
          <input className={`${inputCls} !w-48 !py-1.5 text-sm`} placeholder="Search item" value={search}
                 onChange={(e) => { setSearch(e.target.value); setPage(1); }} />
          <select className={selectCls} value={pageSize} onChange={(e) => { setPageSize(Number(e.target.value)); setPage(1); }}>
            {[5, 10, 20].map((n) => <option key={n} value={n}>{n} per page</option>)}
          </select>
        </>
      }
    >
      {() => shown.length === 0 ? <Empty>No requests yet this month.</Empty> : (
        <>
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead className="text-left text-gray-600 border-b">
                <tr>
                  <th className="py-2 pr-3">Item</th>
                  <th className="py-2 px-3 text-right">This month</th>
                  <th className="py-2 px-3 text-right">Last month</th>
                  <th className="py-2 px-3 text-right">Trend</th>
                  <th className="py-2 px-3 text-right text-purple-700">Next month (est.)</th>
                  <th className="py-2 pl-3">Advice</th>
                </tr>
              </thead>
              <tbody className="divide-y">
                {shown.map((r) => (
                  <tr key={r.item_id}>
                    <td className="py-2 pr-3"><span className="font-medium">{r.description}</span> <span className="text-gray-500">{r.item_code}</span></td>
                    <td className="py-2 px-3 text-right">{r.this_month}</td>
                    <td className="py-2 px-3 text-right">{r.last_month}</td>
                    <td className={`py-2 px-3 text-right ${r.isNew ? "text-blue-700" : r.trend > 0 ? "text-orange-700" : "text-gray-600"}`}>
                      {r.isNew ? "New" : `${r.trend > 0 ? "+" : ""}${r.trend}%`}
                    </td>
                    <td className="py-2 px-3 text-right text-purple-700">{r.predicted}</td>
                    <td className="py-2 pl-3 text-gray-700">{r.advice}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <Pager page={Math.min(page, pages)} pages={pages} onPage={setPage} />
        </>
      )}
    </Section>
  );
}

// ---------------------------------------------------------------------------
/** Least-squares line through the points, one step ahead (never below 0). */
function nextByTrend(values: number[]): number {
  const n = values.length;
  const xs = values.map((_, i) => i + 1);
  const sx = xs.reduce((a, b) => a + b, 0), sy = values.reduce((a, b) => a + b, 0);
  const sxy = xs.reduce((a, x, i) => a + x * values[i], 0), sx2 = xs.reduce((a, x) => a + x * x, 0);
  const d = n * sx2 - sx * sx;
  if (d === 0) return Math.max(0, Math.round(values[n - 1] ?? 0));
  const b = (n * sxy - sx * sy) / d, a = (sy - b * sx) / n;
  return Math.max(0, Math.round(a + b * (n + 1)));
}

export function FastMovingSection() {
  const state = useLoad(() => api.itemVelocity());
  const [category, setCategory] = useState<"all" | "consumable" | "borrowable">("all");
  const [page, setPage] = useState(1);
  const rows = useMemo(
    () => (state.data ?? []).filter((r) => category === "all" || r.item_type === category),
    [state.data, category],
  );
  const pages = Math.max(1, Math.ceil(rows.length / 10));
  const p = Math.min(page, pages);
  const chart = rows.slice((p - 1) * 10, p * 10).map((r, i) => ({
    name: `#${(p - 1) * 10 + i + 1}`,
    item: `${r.description} (${r.item_code})`,
    twoMonthsAgo: r.two_months_ago,
    lastMonth: r.last_month,
    thisMonth: r.this_month,
    forecast: nextByTrend([r.two_months_ago, r.last_month, r.this_month]),
  }));

  return (
    <Section
      title="Fast-Moving Items"
      subtitle="Quantities issued over the last three months, with a next-month estimate."
      state={state}
      testId="section-fast-moving"
      actions={
        <select className={selectCls} value={category} onChange={(e) => { setCategory(e.target.value as typeof category); setPage(1); }}>
          <option value="all">All items</option>
          <option value="consumable">Consumables</option>
          <option value="borrowable">Borrowables</option>
        </select>
      }
    >
      {() => chart.length === 0 ? <Empty>Nothing issued in the last three months.</Empty> : (
        <>
          <ResponsiveContainer width="100%" height={300}>
            <ComposedChart data={chart}>
              <CartesianGrid strokeDasharray="3 3" />
              <XAxis dataKey="name" />
              <YAxis allowDecimals={false} />
              <Tooltip labelFormatter={(_, payload) => String(payload?.[0]?.payload?.item ?? "")} />
              <Legend />
              <Bar dataKey="twoMonthsAgo" name="2 months ago" fill="#93c5fd" />
              <Bar dataKey="lastMonth" name="Last month" fill="#3b82f6" />
              <Bar dataKey="thisMonth" name="This month" fill="#1d4ed8" />
              <Bar dataKey="forecast" name="Next month (forecast)" fill="#c4b5fd" />
            </ComposedChart>
          </ResponsiveContainer>
          <ul className="mt-3 grid sm:grid-cols-2 gap-x-6 text-xs text-gray-600">
            {chart.map((c) => <li key={c.name}><span className="font-semibold">{c.name}</span> {c.item}</li>)}
          </ul>
          <Pager page={p} pages={pages} onPage={setPage} />
        </>
      )}
    </Section>
  );
}

// ---------------------------------------------------------------------------
export function DepartmentSection({ settings }: { settings: Settings | null }) {
  const state = useLoad(() => api.departmentActivity(null));
  const [filter, setFilter] = useState<"all" | "colleges" | "offices">("all");
  const colleges = settings?.colleges ?? [];
  const offices = [...(settings?.offices ?? []), ...(settings?.full_access_departments ?? [])];

  const data = useMemo(() => {
    const counts = new Map((state.data?.rows ?? []).map((r) => [r.name, (r.requests)]));
    if (filter === "colleges") return colleges.map((n) => ({ dept: n, requests: counts.get(n) ?? 0 }));
    if (filter === "offices") return offices.map((n) => ({ dept: n, requests: counts.get(n) ?? 0 }));
    return (state.data?.rows ?? []).map((r) => ({ dept: r.name, requests: r.requests }));
  }, [state.data, filter, colleges, offices]);

  return (
    <Section
      title="Department Activity"
      subtitle="Requests submitted this month, by office (faculty and staff) or college (students)."
      state={state}
      testId="section-departments"
      actions={
        <div className="flex gap-1">
          {(["all", "colleges", "offices"] as const).map((f) => (
            <button key={f} onClick={() => setFilter(f)}
                    className={`px-3 py-1.5 rounded-lg text-sm border ${filter === f ? "bg-[#4A89B0] text-white border-[#4A89B0]" : "bg-white"}`}>
              {f === "all" ? "All" : f === "colleges" ? "Colleges" : "Offices"}
            </button>
          ))}
        </div>
      }
    >
      {() => data.length === 0 ? <Empty>No requests yet this month.</Empty> : (
        <ResponsiveContainer width="100%" height={Math.max(220, data.length * 28)}>
          <BarChart data={data} layout="vertical" margin={{ left: 24 }}>
            <CartesianGrid strokeDasharray="3 3" />
            <XAxis type="number" allowDecimals={false} />
            <YAxis type="category" dataKey="dept" width={220} tick={{ fontSize: 11 }} />
            <Tooltip />
            <Bar dataKey="requests" name="Requests this month" fill="#8b5cf6" />
          </BarChart>
        </ResponsiveContainer>
      )}
    </Section>
  );
}
