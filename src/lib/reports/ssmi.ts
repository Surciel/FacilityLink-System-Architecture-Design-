// Summary of Supplies and Materials Issued (monthly). Same layout as before
// Phase 3. The data now comes from admin_report_month (the ledger, or the
// stored figures of a closed month):
//   Stock Hand       = opening balance of the month
//   1-4              = issued per week (days 1-8, 9-15, 16-22, 23-end)
//   DELIVERY         = delivered during the month (this column was always blank)
//   Total Qty Issued = sum of the four weeks
//   Balance on Hand  = the real closing balance. Returns and stock adjustments
//                      have no column on the form, so on a row that has them
//                      Stock + Delivery - Issued won't equal Balance (question
//                      for GSO, see PHASE_3_REPORTS.md).
// Unit and total cost stay blank while an item has no unit cost.
// The "No." line is unchanged on purpose (F21 deferred).
import { jsPDF } from "jspdf";
import autoTable from "jspdf-autotable";
import type { MonthRow, Signatories } from "../api";
import { monthEnd } from "../api";
import { lastY, requireSignatories, ssmiSignatures } from "./pdfCommon";
import { applyLoanPolicy } from "./loanPolicy";

export interface SsmiPdfInput {
  facility: "JMS" | "GYM-S";
  period: string;                       // YYYY-MM-01
  rows: MonthRow[];
  filter: "normal" | "in-demand";       // in-demand: only items issued this month
  signatories: Signatories | undefined;
}

const blankIfZero = (n: number) => (n ? n : "");

function row(r: MonthRow) {
  const cost = r.unit_cost ?? 0;
  const total = r.issued_total * cost;
  return [
    r.item_code,
    r.description,
    r.opening,
    blankIfZero(r.issued_w1),
    blankIfZero(r.issued_w2),
    blankIfZero(r.issued_w3),
    blankIfZero(r.issued_w4),
    blankIfZero(r.deliveries),
    r.issued_total,
    cost > 0 ? cost.toFixed(2) : "",
    total > 0 ? total.toFixed(2) : "",
    r.closing,
  ];
}

/** Rows that go on the form ("in-demand": only items issued that month). */
export function ssmiRows(rows: MonthRow[], filter: "normal" | "in-demand"): MonthRow[] {
  return filter === "in-demand" ? rows.filter((r) => r.issued_total > 0) : rows;
}

export function buildSsmiPdf(input: SsmiPdfInput): jsPDF {
  const sig = requireSignatories(input.signatories);
  const [year, month] = input.period.split("-").map(Number);
  const start = input.period;
  const end = monthEnd(input.period);
  const lastDay = Number(end.slice(8, 10));
  const m = new Date(Date.UTC(year, month - 1, 1)).toLocaleString("en-US", { month: "short", timeZone: "UTC" }).toUpperCase();

  const doc = new jsPDF("landscape");
  doc.setFont("times");
  const pageWidth = doc.internal.pageSize.width;
  doc.setFontSize(12).text("Pamantasan ng Lungsod ng Maynila", pageWidth / 2, 12, { align: "center" });
  doc.setFont("times", "bold").setFontSize(11)
    .text("SUMMARY OF SUPPLIES AND MATERIALS ISSUED", pageWidth / 2, 18, { align: "center" });
  doc.setFont("times", "normal").text("General Services Office", pageWidth / 2, 24, { align: "center" });
  doc.setFontSize(10).text(`For the Period: ${start} to ${end}`, 15, 32);
  doc.text(`No. GS0${input.facility}-${year}-02`, pageWidth - 15, 32, { align: "right" });

  const head = [
    [
      { content: "Item No.", rowSpan: 3, styles: { valign: "middle" as const, halign: "center" as const } },
      { content: "Item Description", rowSpan: 3, styles: { valign: "middle" as const, halign: "center" as const } },
      { content: "Stock Hand", rowSpan: 3, styles: { valign: "middle" as const, halign: "center" as const } },
      {
        content: "Requisition and Issue Slip Numbers Used for Other Supplies Quantity Issued",
        colSpan: 5, styles: { halign: "center" as const, fontStyle: "bold" as const },
      },
      { content: "Total Qty Issued", rowSpan: 3, styles: { valign: "middle" as const, halign: "center" as const } },
      { content: "Unit Cost\n(PhP)", rowSpan: 3, styles: { valign: "middle" as const, halign: "center" as const } },
      { content: "Total Cost\n(PhP)", rowSpan: 3, styles: { valign: "middle" as const, halign: "center" as const } },
      { content: "Balance on\nHand", rowSpan: 3, styles: { valign: "middle" as const, halign: "center" as const } },
    ],
    [
      { content: `1-8 ${m}`, styles: { halign: "center" as const } },
      { content: `9-15 ${m}`, styles: { halign: "center" as const } },
      { content: `16-22 ${m}`, styles: { halign: "center" as const } },
      { content: `23-${lastDay} ${m}`, styles: { halign: "center" as const } },
      { content: "DELIVERY", rowSpan: 2, styles: { halign: "center" as const, valign: "middle" as const } },
    ],
    [
      { content: "1", styles: { halign: "center" as const, fontStyle: "bold" as const } },
      { content: "2", styles: { halign: "center" as const, fontStyle: "bold" as const } },
      { content: "3", styles: { halign: "center" as const, fontStyle: "bold" as const } },
      { content: "4", styles: { halign: "center" as const, fontStyle: "bold" as const } },
    ],
  ];
  const table = (body: (string | number)[][], opts: { foot: boolean; startY: number }) => {
    autoTable(doc, {
      head,
      body,
      ...(opts.foot ? {
        foot: [[{
          content: `TOTAL AMOUNT ${" . ".repeat(180)}`,
          colSpan: 12,
          styles: {
            halign: "left" as const, fontStyle: "bold" as const, overflow: "hidden" as const,
            fillColor: [255, 255, 255] as [number, number, number], textColor: [0, 0, 0] as [number, number, number],
            lineWidth: 0.1, lineColor: [0, 0, 0] as [number, number, number],
          },
        }]],
        showFoot: "lastPage" as const,
      } : {}),
      startY: opts.startY,
      theme: "grid",
      styles: {
        fontSize: 8, font: "times", lineColor: [0, 0, 0], lineWidth: 0.1, textColor: [0, 0, 0],
        cellPadding: { top: 1, bottom: 1, left: 1.5, right: 1.5 },
      },
      headStyles: { fillColor: [255, 255, 255], halign: "center", valign: "middle", fontStyle: "bold" },
      columnStyles: {
        0: { cellWidth: 24, halign: "center" },
        1: { cellWidth: 70 },
        2: { halign: "center" }, 3: { halign: "center" }, 4: { halign: "center" }, 5: { halign: "center" },
        6: { halign: "center" }, 7: { halign: "center" }, 8: { halign: "center" },
        9: { halign: "right" }, 10: { halign: "right" },
        11: { cellWidth: 25, halign: "center" },
      },
    });
  };

  const { main, borrowables } = applyLoanPolicy(ssmiRows(input.rows, input.filter));
  table(main.map(row), { foot: borrowables.length === 0, startY: 36 });
  if (borrowables.length > 0) {
    doc.setFont("times", "bold").setFontSize(10).text("BORROWABLE ITEMS", 15, lastY(doc) + 6);
    table(borrowables.map(row), { foot: true, startY: lastY(doc) + 8 });
  }
  ssmiSignatures(doc, sig);
  return doc;
}
