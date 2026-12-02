// FacilityLink API (Phase 2).
//
// Every screen talks to the database through these functions, and every
// function is a single supabase.rpc() call. The database checks who is
// calling (the admin functions refuse anyone who isn't an admin), so the
// browser never decides what is allowed. Errors come back as ApiError with
// the database's own plain-language message.

import { supabase } from "../supabaseClient";

// ---------------------------------------------------------------------------
// Types (match the JSON the SQL functions return)
// ---------------------------------------------------------------------------
export type RequesterType = "student" | "faculty";
export type RequestStatus = "pending" | "issued" | "rejected" | "cancelled";
export type ItemType = "consumable" | "borrowable";
export type QtyReason = "only_available" | "allowed_limit" | "other";
export type MovementKind = "OPENING" | "DELIVERY" | "ISSUE" | "RETURN" | "ADJUSTMENT";

export interface FormOptions {
  colleges: string[];
  offices: string[];
  full_access_departments: string[];
}

export interface RequestableItem {
  id: string;
  item_code: string;
  description: string;
  unit_name: string | null;
  on_hand: number;
}

export interface RequestLine {
  id: string;
  item_id: string;
  item_code: string;
  description: string;
  unit_name: string | null;
  item_type: ItemType;
  on_hand: number;
  is_active: boolean;
  qty_requested: number;
  qty_approved: number | null;
  qty_reason: QtyReason | null;
  qty_note: string | null;
  qty_returned: number;
  qty_lost: number;
  due_back: string | null;
}

export interface SupplyRequest {
  id: string;
  ref_no: string;
  status: RequestStatus;
  requester_name: string;
  requester_type: RequesterType;
  student_no: string | null;
  contact_no: string | null;
  college: string | null;
  department: string | null;
  facility_code: string | null;
  requested_at: string;
  created_at: string;
  reviewed_at: string | null;
  reject_reason: string | null;
  cancel_reason: string | null;
  is_backfill: boolean;
  backfill_reason: string | null;
  items: RequestLine[];
}

export interface Item {
  id: string;
  item_code: string;
  description: string;
  facility_id: string | null;
  facility_code: string | null;
  unit_id: string | null;
  unit_name: string | null;
  item_type: ItemType;
  unit_cost: number | null;
  on_hand: number;
  critical_stock: number | null;
  stock_threshold: number | null;
  office_staff_may_request: boolean;
  is_active: boolean;
  archived_at: string | null;
  qty_out_on_loan: number;
}

export interface Movement {
  id: string;
  kind: MovementKind;
  qty_change: number;
  reason: string | null;
  occurred_at: string;
  created_at: string;
  ref_no: string | null;
  requester_name: string | null;
}

export interface Unit { id: string; name: string }
export interface Facility { id: string; code: string; name: string; is_active: boolean }

export interface OpenLoan {
  request_item_id: string;
  request_id: string;
  ref_no: string;
  requester_name: string;
  requester_type: RequesterType;
  student_no: string | null;
  contact_no: string | null;
  department: string | null;
  item_id: string;
  item_code: string;
  description: string;
  qty_lent: number;
  qty_returned: number;
  qty_lost: number;
  qty_out: number;
  issued_at: string | null;
  due_back: string | null;
  is_overdue: boolean;
}

export interface Dashboard {
  total_items: number;
  pending_count: number;
  stale_pending: number;
  requests_today: number;
  issued_today: number;
  open_loans: number;
  overdue_loans: number;
  low_stock: Item[];
  recent: SupplyRequest[];
}

/** Who signs the printed reports (Phase 3). Names are printed as typed. */
export interface Signatory { name: string; designation: string }
export type SignatoryKey =
  | "prepared_by" | "noted_by" | "posted_by"                                        // SSMI
  | "ris_requested_by" | "ris_approved_by" | "ris_issued_by" | "ris_received_by";  // RIS
export type Signatories = Record<SignatoryKey, Signatory>;

export interface Settings {
  allow_over_issue: boolean;
  max_requests_per_hour: number;
  colleges: string[];
  offices: string[];
  full_access_departments: string[];
  facility_by_requester_type?: Record<string, string>;
  cutover_at?: string;
  signatories?: Signatories;
  [key: string]: unknown;
}

export type EditableSetting =
  | "allow_over_issue"
  | "max_requests_per_hour"
  | "colleges"
  | "offices"
  | "full_access_departments"
  | "signatories";

// ---------------------------------------------------------------------------
// Reports (Phase 3). Shapes match the admin_report_* / admin_* analytics
// functions in 20261203120000_phase3_reports.sql.
// ---------------------------------------------------------------------------
/** "ALL" or a facility code. */
export type ReportFacility = "ALL" | "JMS" | "GYM-S";

export interface ReportPeriod {
  period: string;            // first day of the month, YYYY-MM-DD
  status: "open" | "closed";
  is_current: boolean;
  closed_at: string | null;
  reopened_at: string | null;
  reopen_reason: string | null;
  can_close: boolean;
  can_reopen: boolean;
}
export interface ReportPeriods { cutover_at: string | null; periods: ReportPeriod[] }

export interface MonthRow {
  item_id: string;
  item_code: string;
  description: string;
  unit_name: string | null;
  item_type: ItemType;
  facility_code: string | null;
  unit_cost: number | null;
  opening: number;
  deliveries: number;
  issued_w1: number;
  issued_w2: number;
  issued_w3: number;
  issued_w4: number;
  issued_total: number;
  returned: number;
  adjustments: number;
  closing: number;
}
export interface MonthReport {
  period: string;
  facility: ReportFacility;
  is_closed: boolean;
  closed_at: string | null;
  is_cutover_month: boolean;
  rows: MonthRow[];
}

export interface RisLine {
  item_code: string;
  description: string;
  unit_name: string | null;
  item_type: ItemType;
  requester_name: string;
  qty_requested: number;
  qty_issued: number;
}
export interface RisReport { from: string; to: string; facility: ReportFacility; lines: RisLine[] }

export interface AnalyticsSummary { requests_this_week: number; items_out_of_stock: number; cutover_at: string | null }
export interface IssueTrendPoint { period: string; consumables: number; borrowables: number; before_cutover: boolean; is_current: boolean }
export interface TopRequested { item_id: string; item_code: string; description: string; item_type: ItemType; this_month: number; last_month: number }
export interface VelocityRow {
  item_id: string; item_code: string; description: string; item_type: ItemType;
  two_months_ago: number; last_month: number; this_month: number;
}
export interface DepartmentActivity {
  period: string;
  rows: { name: string; requester_type: RequesterType; requests: number; qty_requested: number }[];
}
export interface ConsumableUsage {
  item_id: string; item_code: string; description: string; unit_name: string | null;
  on_hand: number; issued: number; weekly_rate: number; weeks_left: number | null;
}
export interface BorrowableUsage {
  item_id: string; item_code: string; description: string; unit_name: string | null;
  on_hand: number; qty_out: number; owned: number; issued: number; utilization: number;
}
export interface Consumption { days: number; consumables: ConsumableUsage[]; borrowables: BorrowableUsage[] }
export interface ProcurementRow {
  item_id: string; item_code: string; description: string; unit_name: string | null;
  item_type: ItemType; facility_code: string | null;
  on_hand: number; critical_stock: number | null; stock_threshold: number | null;
  is_critical: boolean; weekly_rate: number; weeks_left: number | null; unmet: number;
}
export interface ProcurementSummary { days: number; rows: ProcurementRow[] }

export interface ApproveLine {
  request_item_id: string;
  qty_approved: number;
  qty_reason?: QtyReason | null;
  qty_note?: string | null;
  due_back?: string | null;
}

export interface ItemInput {
  item_code: string;
  description: string;
  unit_id: string | null;
  facility_id: string | null;
  item_type: ItemType;
  unit_cost: number | null;
  critical_stock: number | null;
  stock_threshold: number | null;
  office_staff_may_request: boolean;
  initial_count?: number | null;
}

export interface PastRequestInput {
  requested_at: string;
  reason: string;
  requester_name: string;
  requester_type: RequesterType;
  items: { item_id: string; qty: number; due_back?: string | null }[];
  student_no?: string | null;
  contact_no?: string | null;
  college?: string | null;
  department?: string | null;
}

// ---------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------
export class ApiError extends Error {
  code: string | undefined;
  constructor(message: string, code?: string) {
    super(message);
    this.name = "ApiError";
    this.code = code;
  }
  /** The database refused because the caller isn't signed in as an admin. */
  get notAllowed() {
    return this.code === "42501";
  }
}

function friendly(err: { message?: string; code?: string } | null): ApiError {
  const code = err?.code;
  if (code === "42501") return new ApiError("You don't have permission to do that. Please sign in again.", code);
  if (code === "PGRST202") return new ApiError("The database is missing a function this page needs. Have the latest migrations (Phases 0-3) been applied?", code);
  if (!err?.message || /fetch|network/i.test(err.message)) {
    return new ApiError("Can't reach the server. Check the connection and try again.", code);
  }
  return new ApiError(err.message, code);
}

/** Message to show for any thrown value. */
export function errorMessage(e: unknown): string {
  if (e instanceof Error) return e.message;
  return "Something went wrong. Please try again.";
}

async function rpc<T>(fn: string, args?: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase.rpc(fn, args ?? {});
  if (error) throw friendly(error);
  return data as T;
}

// ---------------------------------------------------------------------------
// Request page (anyone)
// ---------------------------------------------------------------------------
export const api = {
  formOptions: () => rpc<FormOptions>("get_request_form_options"),

  requestableItems: (requesterType: RequesterType, department: string | null) =>
    rpc<RequestableItem[]>("list_requestable_items", {
      p_requester_type: requesterType,
      p_department: department,
    }),

  submitRequest: async (input: {
    requester_name: string;
    requester_type: RequesterType;
    items: { item_id: string; qty: number }[];
    student_no?: string | null;
    contact_no?: string | null;
    college?: string | null;
    department?: string | null;
  }) => {
    const rows = await rpc<{ request_id: string; ref_no: string }[]>("submit_request", {
      p_requester_name: input.requester_name,
      p_requester_type: input.requester_type,
      p_items: input.items,
      p_student_no: input.student_no ?? null,
      p_contact_no: input.contact_no ?? null,
      p_college: input.college ?? null,
      p_department: input.department ?? null,
    });
    return rows[0];
  },

  // -------------------------------------------------------------------------
  // Admin: sign-in check
  // -------------------------------------------------------------------------
  isAdmin: () => rpc<boolean>("is_admin"),

  // -------------------------------------------------------------------------
  // Admin: reads
  // -------------------------------------------------------------------------
  dashboard: () => rpc<Dashboard>("admin_dashboard"),

  listRequests: (opts: {
    status: RequestStatus | "all";
    search?: string;
    limit: number;
    offset: number;
    sort?: "newest" | "oldest";
  }) =>
    rpc<{ total: number; rows: SupplyRequest[] }>("admin_list_requests", {
      p_status: opts.status,
      p_search: opts.search?.trim() || null,
      p_limit: opts.limit,
      p_offset: opts.offset,
      p_sort: opts.sort ?? "newest",
    }),

  getRequest: (id: string) => rpc<SupplyRequest | null>("admin_get_request", { p_request_id: id }),

  listItems: (includeArchived = false) =>
    rpc<Item[]>("admin_list_items", { p_include_archived: includeArchived }),

  itemMovements: (itemId: string, limit = 50) =>
    rpc<Movement[]>("admin_item_movements", { p_item_id: itemId, p_limit: limit }),

  listUnits: () => rpc<Unit[]>("admin_list_units"),
  listFacilities: () => rpc<Facility[]>("admin_list_facilities"),
  listOpenLoans: () => rpc<OpenLoan[]>("admin_list_open_loans"),
  getSettings: () => rpc<Settings>("admin_get_settings"),

  // -------------------------------------------------------------------------
  // Admin: requests
  // -------------------------------------------------------------------------
  approveAndIssue: (requestId: string, lines: ApproveLine[]) =>
    rpc<{ request_item_id: string; item_code: string; qty_issued: number; on_hand_after: number }[]>(
      "approve_and_issue",
      { p_request_id: requestId, p_items: lines },
    ),

  rejectRequest: (requestId: string, reason: string) =>
    rpc<void>("reject_request", { p_request_id: requestId, p_reason: reason }),

  cancelRequest: (requestId: string, reason: string | null) =>
    rpc<void>("cancel_request", { p_request_id: requestId, p_reason: reason }),

  recordPastRequest: async (input: PastRequestInput) => {
    const rows = await rpc<{ request_id: string; ref_no: string; stock_deducted: boolean }[]>(
      "record_past_request",
      {
        p_requested_at: input.requested_at,
        p_reason: input.reason,
        p_requester_name: input.requester_name,
        p_requester_type: input.requester_type,
        p_items: input.items,
        p_student_no: input.student_no ?? null,
        p_contact_no: input.contact_no ?? null,
        p_college: input.college ?? null,
        p_department: input.department ?? null,
      },
    );
    return rows[0];
  },

  // -------------------------------------------------------------------------
  // Admin: loans
  // -------------------------------------------------------------------------
  recordReturn: async (requestItemId: string, qtyReturned: number, qtyLost: number, note: string | null, returnedAt?: string) => {
    const rows = await rpc<{ qty_out: number; on_hand_after: number }[]>("record_return", {
      p_request_item_id: requestItemId,
      p_qty_returned: qtyReturned,
      p_qty_lost: qtyLost,
      p_note: note,
      ...(returnedAt ? { p_returned_at: returnedAt } : {}),
    });
    return rows[0];
  },

  // -------------------------------------------------------------------------
  // Admin: stock and items
  // -------------------------------------------------------------------------
  recordDelivery: (itemId: string, qty: number, deliveredAt: string | null, note: string | null) =>
    rpc<number>("record_delivery", {
      p_item_id: itemId,
      p_qty: qty,
      ...(deliveredAt ? { p_delivered_at: deliveredAt } : {}),
      p_note: note,
    }),

  adjustStock: (itemId: string, change: number, reason: string) =>
    rpc<number>("adjust_stock", { p_item_id: itemId, p_qty_change: change, p_reason: reason }),

  /** Returns on_hand after the count. */
  setStockCount: (itemId: string, counted: number, reason: string) =>
    rpc<number>("set_stock_count", { p_item_id: itemId, p_counted: counted, p_reason: reason }),

  archiveItem: (itemId: string) => rpc<void>("archive_item", { p_item_id: itemId }),
  restoreItem: (itemId: string) => rpc<void>("restore_item", { p_item_id: itemId }),

  saveItem: (itemId: string | null, input: ItemInput) =>
    rpc<string>("save_item", {
      p_item_id: itemId,
      p_item_code: input.item_code,
      p_description: input.description,
      p_unit_id: input.unit_id,
      p_facility_id: input.facility_id,
      p_item_type: input.item_type,
      p_unit_cost: input.unit_cost,
      p_critical_stock: input.critical_stock,
      p_stock_threshold: input.stock_threshold,
      p_office_staff_may_request: input.office_staff_may_request,
      p_initial_count: itemId ? null : input.initial_count ?? null,
    }),

  addUnit: (name: string) => rpc<string>("admin_add_unit", { p_name: name }),

  updateSetting: (key: EditableSetting, value: unknown) =>
    rpc<void>("admin_update_setting", { p_key: key, p_value: value }),

  // -------------------------------------------------------------------------
  // Admin: reports and analytics (Phase 3)
  // -------------------------------------------------------------------------
  listReportPeriods: () => rpc<ReportPeriods>("admin_list_report_periods"),

  /** One month per item: stored figures if closed, live otherwise. `period` is YYYY-MM-01. */
  reportMonth: (period: string, facility: ReportFacility) =>
    rpc<MonthReport>("admin_report_month", { p_period: period, p_facility: facility }),

  /** RIS lines for an inclusive date range (Manila days, YYYY-MM-DD). */
  reportRis: (from: string, to: string, facility: ReportFacility) =>
    rpc<RisReport>("admin_report_ris", { p_from: from, p_to: to, p_facility: facility }),

  closeMonth: (period: string) =>
    rpc<{ period: string; items: number; issued_total: number; deliveries: number }>("close_month", { p_period: period }),

  reopenMonth: (period: string, reason: string) =>
    rpc<void>("reopen_month", { p_period: period, p_reason: reason }),

  analyticsSummary: () => rpc<AnalyticsSummary>("admin_analytics_summary"),
  issueTrend: (months: number) => rpc<IssueTrendPoint[]>("admin_issue_trend", { p_months: months }),
  topRequested: () => rpc<TopRequested[]>("admin_top_requested"),
  itemVelocity: () => rpc<VelocityRow[]>("admin_item_velocity"),
  departmentActivity: (period: string | null = null) =>
    rpc<DepartmentActivity>("admin_department_activity", { p_period: period }),
  consumption: (days = 30) => rpc<Consumption>("admin_consumption", { p_days: days }),
  procurementSummary: (days = 30) => rpc<ProcurementSummary>("admin_procurement_summary", { p_days: days }),
};

// ---------------------------------------------------------------------------
// Formatting helpers shared by the screens
// ---------------------------------------------------------------------------
export const MANILA = "Asia/Manila";

const MONTHS = ["January", "February", "March", "April", "May", "June", "July",
                "August", "September", "October", "November", "December"];

/** "2026-11-01" -> "November 2026" (no time zone shift). */
export function monthLabel(period: string): string {
  const [y, m] = period.split("-").map(Number);
  return `${MONTHS[m - 1]} ${y}`;
}

/** Plain-date arithmetic on YYYY-MM-DD strings, with no time zone involved. */
export function addDays(date: string, days: number): string {
  const [y, m, d] = date.split("-").map(Number);
  const t = new Date(Date.UTC(y, m - 1, d + days));
  return t.toISOString().slice(0, 10);
}

/** Last day of the month that `period` (YYYY-MM-..) is in, as YYYY-MM-DD. */
export function monthEnd(period: string): string {
  const [y, m] = period.split("-").map(Number);
  return new Date(Date.UTC(y, m, 0)).toISOString().slice(0, 10);
}

export function formatDateTime(iso: string | null | undefined): string {
  if (!iso) return "";
  return new Date(iso).toLocaleString("en-PH", {
    timeZone: MANILA, year: "numeric", month: "short", day: "numeric", hour: "numeric", minute: "2-digit",
  });
}

export function formatDate(iso: string | null | undefined): string {
  if (!iso) return "";
  // A plain date ("2026-12-05") is shown as is, without a time zone shift.
  const d = /^\d{4}-\d{2}-\d{2}$/.test(iso) ? new Date(iso + "T00:00:00+08:00") : new Date(iso);
  return d.toLocaleDateString("en-PH", { timeZone: MANILA, year: "numeric", month: "short", day: "numeric" });
}

/** Today's date in Manila as YYYY-MM-DD. */
export function manilaToday(): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: MANILA }).format(new Date());
}

/** A datetime-local value (Manila wall time) as an ISO string. */
export function manilaLocalToIso(local: string): string {
  return new Date(local + ":00+08:00").toISOString();
}

export const STATUS_LABEL: Record<RequestStatus, string> = {
  pending: "Pending",
  issued: "Issued",
  rejected: "Rejected",
  cancelled: "Cancelled",
};

export const MOVEMENT_LABEL: Record<MovementKind, string> = {
  OPENING: "Opening count",
  DELIVERY: "Delivery",
  ISSUE: "Issued",
  RETURN: "Returned",
  ADJUSTMENT: "Adjustment",
};

export const QTY_REASON_LABEL: Record<QtyReason, string> = {
  only_available: "Only this many available",
  allowed_limit: "Allowed limit",
  other: "Other",
};
