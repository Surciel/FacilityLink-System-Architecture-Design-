// Shared pieces of the printed PLM forms (Phase 3).
// The layouts are the ones the old AnalyticsPage drew; only the data changed.
import { jsPDF } from "jspdf";
import autoTable from "jspdf-autotable";
import type { Signatories } from "../api";

export const FULL_MONTHS = [
  "January", "February", "March", "April", "May", "June",
  "July", "August", "September", "October", "November", "December",
];

/** Where the last autoTable ended. */
export function lastY(doc: jsPDF): number {
  return (doc as unknown as { lastAutoTable: { finalY: number } }).lastAutoTable.finalY;
}

/** The report needs signatories; they live in Settings since Phase 3. */
export function requireSignatories(s: Signatories | undefined): Signatories {
  if (!s) throw new Error("Set the report signatories in Settings first.");
  return s;
}

/** Portrait PLM header used by the RIS and the procurement summary. */
export function plmHeader(doc: jsPDF, title: string): void {
  const pageWidth = doc.internal.pageSize.width;
  doc.setFont("times", "normal").setFontSize(9);
  doc.text("Republic of the Philippines", pageWidth / 2, 15, { align: "center" });
  doc.setFont("times", "bold").setFontSize(10);
  doc.text("PAMANTASAN NG LUNGSOD NG MAYNILA", pageWidth / 2, 20, { align: "center" });
  doc.setFont("times", "normal").setFontSize(9);
  doc.text("(University of the City of Manila)\nIntramuros, Manila", pageWidth / 2, 24, { align: "center" });
  doc.setFont("times", "bold");
  doc.text("GYMNASIUM MANAGEMENT SECTION", pageWidth / 2, 34, { align: "center" });
  doc.setFontSize(14).text(title, pageWidth / 2, 42, { align: "center" });
}

/** RIS signature block: Requested / Approved / Issued / Received by. */
export function risSignatures(doc: jsPDF, s: Signatories): void {
  autoTable(doc, {
    startY: lastY(doc),
    theme: "grid",
    styles: { fontSize: 8, font: "times", lineColor: [0, 0, 0], lineWidth: 0.1, cellPadding: 1.5, textColor: [0, 0, 0] },
    body: [
      ["", "Requested by:", "Approved by:", "Issued by:", "Received by:"],
      ["Signature:", "", "", "", ""],
      ["Printed Name:", s.ris_requested_by.name, s.ris_approved_by.name, s.ris_issued_by.name, s.ris_received_by.name],
      ["Designation:", s.ris_requested_by.designation, s.ris_approved_by.designation,
        s.ris_issued_by.designation, s.ris_received_by.designation],
      ["Date:", "", "", "", ""],
    ],
    columnStyles: { 0: { fontStyle: "italic", cellWidth: 25 } },
  });
}

/** SSMI signature block: Prepared / Noted / Posted in the SLC by. */
export function ssmiSignatures(doc: jsPDF, s: Signatories): void {
  const cell = (label: string, p: { name: string; designation: string }) => ({
    content: `${label}\n\n\n${p.name}\n${p.designation}`,
    styles: { halign: "left" as const },
  });
  autoTable(doc, {
    startY: lastY(doc),
    theme: "grid",
    styles: { fontSize: 9, font: "times", lineColor: [0, 0, 0], lineWidth: 0.1, textColor: [0, 0, 0], cellPadding: 4 },
    body: [[
      cell("Prepared by:", s.prepared_by),
      cell("Noted by:", s.noted_by),
      cell("Posted in the SLC by:", s.posted_by),
    ]],
  });
}
