// Analytics & Reports (Phase 3). Every number comes from the stock ledger
// through database functions (src/lib/api.ts); this page reads no table directly.
// The sections live in ./analytics/, the printed forms in src/lib/reports/.
import { api, type Settings } from "../../lib/api";
import { PageHeader } from "../components/admin/ui";
import { DepartmentSection, FastMovingSection, ItemTrendSection, SummaryCards } from "./analytics/DemandSections";
import { ConsumptionSection, IssueTrendSection } from "./analytics/StockSections";
import { ReportsPanel } from "./analytics/ReportsPanel";
import { useLoad } from "./analytics/shared";

export function AnalyticsPage() {
  // Settings: department lists for the charts, signatories for the printed forms
  const settings = useLoad<Settings>(() => api.getSettings());

  return (
    <div className="space-y-6">
      <PageHeader
        title="Analytics & Reports"
        subtitle="Requests, issues and stock, straight from the stock ledger."
      />
      <SummaryCards />
      <ItemTrendSection />
      <FastMovingSection />
      <div className="grid xl:grid-cols-2 gap-6">
        <DepartmentSection settings={settings.data} />
        <IssueTrendSection />
      </div>
      <ConsumptionSection />
      <ReportsPanel settings={settings.data} />
    </div>
  );
}
