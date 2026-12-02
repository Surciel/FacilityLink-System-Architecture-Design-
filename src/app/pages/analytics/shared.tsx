// Small helpers shared by the Analytics sections.
import { useCallback, useEffect, useState, type ReactNode } from "react";
import { errorMessage } from "../../../lib/api";
import { Card, ErrorBox, Loading } from "../../components/admin/ui";

/** Loads data once (and again when `deps` change). Each section loads on its own,
 *  so one failing call doesn't blank the whole page. */
export function useLoad<T>(fn: () => Promise<T>, deps: unknown[] = []) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState<string | null>(null);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const reload = useCallback(async () => {
    try {
      setData(await fn());
      setError(null);
    } catch (e) {
      setError(errorMessage(e));
    }
  }, deps);
  useEffect(() => {
    reload();
  }, [reload]);
  return { data, error, reload };
}

/** A titled card that shows loading and error states for its data. */
export function Section<T>({
  title, subtitle, actions, state, testId, children,
}: {
  title: string;
  subtitle?: string;
  actions?: ReactNode;
  state: { data: T | null; error: string | null; reload: () => void };
  testId?: string;
  children: (data: T) => ReactNode;
}) {
  return (
    <Card className="p-5" >
      <div data-testid={testId}>
        <div className="flex flex-col sm:flex-row sm:items-start sm:justify-between gap-3 mb-4">
          <div>
            <h2 className="text-lg font-semibold text-gray-900">{title}</h2>
            {subtitle && <p className="text-sm text-gray-600 mt-0.5">{subtitle}</p>}
          </div>
          {actions && <div className="flex flex-wrap gap-2">{actions}</div>}
        </div>
        {state.error && !state.data ? (
          <ErrorBox message={state.error} onRetry={state.reload} />
        ) : !state.data ? (
          <Loading />
        ) : (
          children(state.data)
        )}
      </div>
    </Card>
  );
}

export function Pager({ page, pages, onPage }: { page: number; pages: number; onPage: (p: number) => void }) {
  if (pages <= 1) return null;
  return (
    <div className="flex items-center justify-end gap-2 mt-3 text-sm">
      <button className="px-2 py-1 rounded border disabled:opacity-40" disabled={page <= 1} onClick={() => onPage(page - 1)}>
        Previous
      </button>
      <span className="text-gray-600">Page {page} of {pages}</span>
      <button className="px-2 py-1 rounded border disabled:opacity-40" disabled={page >= pages} onClick={() => onPage(page + 1)}>
        Next
      </button>
    </div>
  );
}

export const selectCls = "px-3 py-1.5 border border-gray-300 rounded-lg text-sm bg-white";

/** "2026-11-01" -> "Nov" */
export function shortMonth(period: string): string {
  const [y, m] = period.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, 1)).toLocaleString("en-US", { month: "short", timeZone: "UTC" });
}
