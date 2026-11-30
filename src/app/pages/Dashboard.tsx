import { useCallback, useEffect, useState } from "react";
import { Link } from "react-router";
import { AlertTriangle, CheckCircle2, ClipboardList, Clock, Inbox, PackageOpen } from "lucide-react";
import { supabase } from "../../supabaseClient";
import { api, errorMessage, formatDateTime, type Dashboard as DashboardData } from "../../lib/api";
import { Card, Empty, ErrorBox, Loading, PageHeader, StatusBadge } from "../components/admin/ui";

export function Dashboard() {
  const [data, setData] = useState<DashboardData | null>(null);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await api.dashboard());
      setError(null);
    } catch (e) {
      setError(errorMessage(e));
    }
  }, []);

  useEffect(() => {
    load();
    const channel = supabase
      .channel("dashboard-requests")
      .on("postgres_changes", { event: "*", schema: "public", table: "supply_requests" }, () => load())
      .subscribe();
    return () => {
      supabase.removeChannel(channel);
    };
  }, [load]);

  if (error && !data) return <ErrorBox message={error} onRetry={load} />;
  if (!data) return <Loading />;

  const stats = [
    { label: "Pending requests", value: data.pending_count, icon: Inbox, to: "/admin/inbox", tone: "text-amber-600 bg-amber-50",
      note: data.stale_pending > 0 ? `${data.stale_pending} from before today` : undefined },
    { label: "Issued today", value: data.issued_today, icon: CheckCircle2, to: "/admin/inbox?status=issued", tone: "text-green-600 bg-green-50",
      note: `${data.requests_today} received today` },
    { label: "Lent out", value: data.open_loans, icon: ClipboardList, to: "/admin/loans", tone: "text-blue-600 bg-blue-50",
      note: data.overdue_loans > 0 ? `${data.overdue_loans} overdue` : undefined },
    { label: "Items", value: data.total_items, icon: PackageOpen, to: "/admin/inventory", tone: "text-gray-700 bg-gray-100",
      note: data.low_stock.length > 0 ? `${data.low_stock.length} low on stock` : undefined },
  ];

  return (
    <div className="space-y-6">
      <PageHeader title="Dashboard" subtitle="Today at a glance. Updates by itself when requests come in." />
      {error && <ErrorBox message={error} onRetry={load} />}

      <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
        {stats.map((s) => {
          const Icon = s.icon;
          return (
            <Link key={s.label} to={s.to} className="block">
              <Card className="p-4 hover:shadow-md transition-shadow h-full">
                <div className="flex items-center justify-between">
                  <span className="text-sm text-gray-600">{s.label}</span>
                  <span className={`p-2 rounded-lg ${s.tone}`}><Icon className="w-5 h-5" /></span>
                </div>
                <div className="text-3xl font-bold text-gray-900 mt-2" data-testid={`stat-${s.label}`}>{s.value}</div>
                {s.note && <div className="text-xs text-gray-500 mt-1">{s.note}</div>}
              </Card>
            </Link>
          );
        })}
      </div>

      <div className="grid lg:grid-cols-2 gap-6">
        <Card>
          <div className="px-5 py-4 border-b flex items-center justify-between">
            <h2 className="font-semibold text-gray-900 flex items-center gap-2"><Clock className="w-4 h-4" /> Latest requests</h2>
            <Link to="/admin/inbox" className="text-sm text-[#3776A0] hover:underline">Open Inbox</Link>
          </div>
          {data.recent.length === 0 ? (
            <Empty>No requests yet.</Empty>
          ) : (
            <ul className="divide-y">
              {data.recent.map((r) => (
                <li key={r.id}>
                  <Link to={`/admin/inbox?status=all&q=${encodeURIComponent(r.ref_no)}`} className="flex items-center justify-between gap-3 px-5 py-3 hover:bg-gray-50">
                    <div className="min-w-0">
                      <div className="font-medium text-gray-900 truncate">{r.requester_name}</div>
                      <div className="text-xs text-gray-500 truncate">
                        {r.ref_no} · {r.items.length} item{r.items.length === 1 ? "" : "s"} · {formatDateTime(r.requested_at)}
                      </div>
                    </div>
                    <StatusBadge status={r.status} />
                  </Link>
                </li>
              ))}
            </ul>
          )}
        </Card>

        <Card>
          <div className="px-5 py-4 border-b flex items-center justify-between">
            <h2 className="font-semibold text-gray-900 flex items-center gap-2"><AlertTriangle className="w-4 h-4 text-amber-600" /> Low on stock</h2>
            <Link to="/admin/inventory?filter=low" className="text-sm text-[#3776A0] hover:underline">Open Inventory</Link>
          </div>
          {data.low_stock.length === 0 ? (
            <Empty>Nothing is at or below its reorder level.</Empty>
          ) : (
            <ul className="divide-y max-h-96 overflow-y-auto">
              {data.low_stock.map((i) => {
                const critical = i.critical_stock != null && i.on_hand <= i.critical_stock;
                return (
                  <li key={i.id} className="flex items-center justify-between gap-3 px-5 py-3">
                    <div className="min-w-0">
                      <div className="font-medium text-gray-900 truncate">{i.description}</div>
                      <div className="text-xs text-gray-500">{i.item_code} · reorder at {i.stock_threshold}</div>
                    </div>
                    <span className={`text-sm font-semibold px-2 py-0.5 rounded ${critical ? "bg-red-100 text-red-800" : "bg-amber-100 text-amber-800"}`}>
                      {i.on_hand} {i.unit_name ?? ""}
                    </span>
                  </li>
                );
              })}
            </ul>
          )}
        </Card>
      </div>
    </div>
  );
}
