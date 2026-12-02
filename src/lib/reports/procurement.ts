// Procurement Decision Summary. Same header and look as before Phase 3.
// Data from admin_procurement_summary: items at or below their critical
// level (as before), plus items whose requests were cut because only part
// was available ("unmet demand", new). Weeks left uses the issue rate of the
// last `days` days.
import { jsPDF } from "jspdf";
import autoTable from "jspdf-autotable";
import type { ProcurementRow } from "../api";
import { FULL_MONTHS, plmHeader } from "./pdfCommon";

export interface ProcurementPdfInput {
  rows: ProcurementRow[];
  days: number;
  generatedAt: Date;
}

export function buildProcurementPdf(input: ProcurementPdfInput): jsPDF {
  const doc = new jsPDF("portrait");
  const pageWidth = doc.internal.pageSize.width;
  const pageHeight = doc.internal.pageSize.height;
  const margin = 14;
  const manilaParts = new Intl.DateTimeFormat("en-US", { timeZone: "Asia/Manila", year: "numeric", month: "numeric" })
    .formatToParts(input.generatedAt);
  const year = Number(manilaParts.find((p) => p.type === "year")?.value);
  const monthName = FULL_MONTHS[Number(manilaParts.find((p) => p.type === "month")?.value) - 1];

  plmHeader(doc, "PROCUREMENT DECISION SUMMARY");
  doc.setFont("times", "normal").setFontSize(10);
  doc.text(`Reporting Period: ${monthName} ${year}`, margin, 52);
  doc.text(
    `Generated: ${input.generatedAt.toLocaleDateString("en-PH", {
      timeZone: "Asia/Manila", year: "numeric", month: "long", day: "numeric", hour: "2-digit", minute: "2-digit",
    })}`,
    pageWidth - margin, 52, { align: "right" },
  );

  doc.setFont("times", "bold").setFontSize(12);
  doc.text("ITEMS TO PROCURE", pageWidth / 2, 62, { align: "center" });
  doc.setFont("times", "normal").setFontSize(9);
  doc.text(
    `At or below critical level, or requested but cut because only part was available (last ${input.days} days)`,
    pageWidth / 2, 67, { align: "center" },
  );

  // GYM items first, then JMS, then the rest (as before)
  const rank = (code: string) => (code.startsWith("GYM") ? "0" : code.startsWith("JMS") ? "1" : "2") + code;
  const sorted = [...input.rows].sort((a, b) => rank(a.item_code.toUpperCase()).localeCompare(rank(b.item_code.toUpperCase())));
  const body = sorted.map((r) => [
    r.item_code,
    r.description,
    String(r.on_hand),
    r.critical_stock == null ? "" : String(r.critical_stock),
    r.weeks_left == null ? "" : String(r.weeks_left),
    r.unmet > 0 ? String(r.unmet) : "",
  ]);

  const available = pageWidth - margin * 2;
  const w = [0.12, 0.46, 0.1, 0.1, 0.1].map((f) => Math.round(available * f));
  w.push(available - w.reduce((a, b) => a + b, 0));

  autoTable(doc, {
    startY: 72,
    margin: { left: margin, right: margin },
    tableWidth: available,
    head: [[
      { content: "Item No.", styles: { halign: "center" as const } },
      { content: "Item Description", styles: { halign: "left" as const } },
      { content: "Current Stock", styles: { halign: "center" as const } },
      { content: "Critical Level", styles: { halign: "center" as const } },
      { content: "Weeks Left", styles: { halign: "center" as const } },
      { content: `Unmet (${input.days} days)`, styles: { halign: "center" as const } },
    ]],
    body: body.length > 0 ? body : [["Nothing to procure right now", "", "", "", "", ""]],
    theme: "grid",
    styles: { font: "times", fontSize: 9, textColor: [0, 0, 0], lineColor: [0, 0, 0], cellPadding: { top: 3, bottom: 3, left: 3, right: 3 } },
    headStyles: { fillColor: [255, 255, 255], textColor: [0, 0, 0], fontStyle: "bold", lineColor: [0, 0, 0] },
    alternateRowStyles: { fillColor: [240, 240, 240] },
    columnStyles: {
      0: { cellWidth: w[0], halign: "center" as const },
      1: { cellWidth: w[1] },
      2: { cellWidth: w[2], halign: "center" as const },
      3: { cellWidth: w[3], halign: "center" as const },
      4: { cellWidth: w[4], halign: "center" as const },
      5: { cellWidth: w[5], halign: "center" as const },
    },
  });

  const totalPages = doc.getNumberOfPages();
  for (let p = 1; p <= totalPages; p++) {
    doc.setPage(p);
    doc.setFont("times", "normal").setFontSize(8);
    doc.text(`Page ${p} of ${totalPages}`, pageWidth - margin, pageHeight - 8, { align: "right" });
    doc.text(`${monthName} ${year}`, margin, pageHeight - 8);
  }
  return doc;
}
