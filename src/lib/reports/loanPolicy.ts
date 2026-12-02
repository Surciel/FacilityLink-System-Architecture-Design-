// D6 GAP: how borrowable loans appear on the SSMI and RIS is still waiting on GSO.
//
// Until GSO answers, the reports keep what they did before Phase 3: borrowable
// items are listed and counted exactly like consumables ("same_as_consumables").
// That is the status quo, not a decision.
//
// When GSO answers, change LOAN_POLICY below. Nothing in the database needs to
// change: every report row already carries item_type, and the stored monthly
// figures keep issued and returned separately per item.
//   "same_as_consumables"  borrowables stay in the main table (today)
//   "separate"             borrowables move to their own table on the form
//   "excluded"             borrowables are left off the SSMI and RIS
// Then update the PDF checks in supabase/local-tests/phase3/e2e (see
// mark_down_texts/PHASE_3_REPORTS.md, "D6 gap").
import type { ItemType } from "../api";

export type LoanPolicy = "same_as_consumables" | "separate" | "excluded";

export const LOAN_POLICY: LoanPolicy = "same_as_consumables";

/** Splits report rows into the main table and (for "separate") a borrowables table. */
export function applyLoanPolicy<T extends { item_type: ItemType }>(
  rows: T[],
  policy: LoanPolicy = LOAN_POLICY,
): { main: T[]; borrowables: T[] } {
  switch (policy) {
    case "separate":
      return {
        main: rows.filter((r) => r.item_type !== "borrowable"),
        borrowables: rows.filter((r) => r.item_type === "borrowable"),
      };
    case "excluded":
      return { main: rows.filter((r) => r.item_type !== "borrowable"), borrowables: [] };
    case "same_as_consumables":
    default:
      return { main: rows, borrowables: [] };
  }
}
