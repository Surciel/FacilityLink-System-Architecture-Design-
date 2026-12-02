// Requisition and Issue Slip (weekly and daily). Same layout as before Phase 3.
// What changed is the data (admin_report_ris):
//   * only issued requests appear (pending, rejected and cancelled never do; F7);
//   * the week includes its last day (F8);
//   * Requisition Quantity is what was requested, Issuance Quantity is what
//     was actually given (before, both showed the requested amount).
// RIS numbering is unchanged on purpose (F21 deferred).
import { jsPDF } from "jspdf";
import autoTable from "jspdf-autotable";
import type { RisLine, Signatories } from "../api";
import { FULL_MONTHS, lastY, plmHeader, requireSignatories, risSignatures } from "./pdfCommon";
import { applyLoanPolicy } from "./loanPolicy";

export interface RisPdfInput {
  variant: "weekly" | "daily";
  year: number;
  month: number;          // 1-12
  /** Bottom-right header cell, e.g. "Week 1 (1-8)" or "Date: 2026-12-03". */
  periodLabel: string;
  lines: RisLine[];
  signatories: Signatories | undefined;
}

const row = (l: RisLine) => [l.item_code, l.description, l.qty_requested, l.qty_issued, l.requester_name, ""];

export function buildRisPdf(input: RisPdfInput): jsPDF {
  const sig = requireSignatories(input.signatories);
  const doc = new jsPDF("portrait");
  doc.setFont("times");
  plmHeader(doc, "REQUISITION AND ISSUE SLIP");

  const mm = String(input.month).padStart(2, "0");
  autoTable(doc, {
    body: [
      ["Division :", "Responsibility Center", `RIS No.: ${input.year}-${mm}-001`, FULL_MONTHS[input.month - 1].toUpperCase()],
      ["Office : GSO", "Code", "SAI No.:", input.periodLabel],
    ],
    startY: 48,
    ...(input.variant === "weekly" ? { margin: { left: 14, right: 14 }, tableWidth: 182 } : {}),
    theme: "plain",
    styles: {
      fontSize: 9, font: "times", textColor: [0, 0, 0], lineColor: [0, 0, 0],
      lineWidth: 0.1, fontStyle: "bold", cellPadding: 1.5,
    },
    columnStyles: {
      0: { cellWidth: 35 },
      1: { cellWidth: 50 },
      3: { cellWidth: 30, halign: "center", fontStyle: "normal" },
    },
  });

  const qtyLabel = input.variant === "weekly" ? "Quantity" : "Qty";
  const table = (body: (string | number)[][], title?: string) => {
    autoTable(doc, {
      head: [
        ...(title ? [[{ content: title, colSpan: 6, styles: { halign: "left" as const } }]] : []),
        [
          { content: "Stock No.", rowSpan: 2, styles: { halign: "center", valign: "middle" } },
          { content: "Requisition", colSpan: 2, styles: { halign: "center" } },
          { content: "Issuance", colSpan: 3, styles: { halign: "center" } },
        ],
        [
          { content: "Description", styles: { halign: "center" } },
          { content: qtyLabel, styles: { halign: "center" } },
          { content: qtyLabel, styles: { halign: "center" } },
          { content: "Name", styles: { halign: "center" } },
          { content: "Remarks", styles: { halign: "center" } },
        ],
      ],
      body,
      startY: lastY(doc),
      margin: { left: 14, right: 14 },
      tableWidth: 182,
      theme: "grid",
      styles: { fontSize: 8, font: "times", lineColor: [0, 0, 0], lineWidth: 0.1, cellPadding: 1.5, textColor: [0, 0, 0] },
      headStyles: { fillColor: [240, 240, 240], textColor: [0, 0, 0], fontStyle: "bold", halign: "center" },
      columnStyles: {
        0: { cellWidth: 18, halign: "center" },
        1: { cellWidth: 68 },
        2: { cellWidth: 14, halign: "center" },
        3: { cellWidth: 14, halign: "center" },
        4: { cellWidth: 28, halign: "center" },
        5: { cellWidth: 40, halign: "center" },
      },
    });
  };

  const { main, borrowables } = applyLoanPolicy(input.lines);
  const body: (string | number)[][] = main.map(row);
  while (body.length < 15) body.push(["", "", "", "", "", ""]);
  table(body);
  if (borrowables.length > 0) table(borrowables.map(row), "BORROWABLE ITEMS");

  risSignatures(doc, sig);
  return doc;
}
