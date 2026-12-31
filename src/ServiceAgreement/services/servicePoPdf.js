// The PDF of an auto-issued Service PO. Ordinary POs get their PDF from the frontend, but a Service PO is issued by the
// backend with no browser open. Written directly (A4, built-in Helvetica) so the backend needs no PDF library.
// Helvetica has no rupee sign or Indian-language letters: amounts print as "Rs." and other such letters as "?".

const PAGE = { width: 595, height: 842, margin: 40 };
const RIGHT = PAGE.width - PAGE.margin;

// Helvetica advance widths (1/1000 of the font size) for the characters 32..126.
const WIDTHS = [
  278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556, 556, 556, 556, 556, 556, 556,
  278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667,
  611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556, 333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833,
  556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
];

const clean = (v) =>
  String(v ?? "")
    .replace(/[‘’]/g, "'")
    .replace(/[“”]/g, '"')
    .replace(/[–—]/g, "-")
    .replace(/₹/g, "Rs.")
    .replace(/[^\x20-\x7e\n]/g, "?");

// Bold is a little wider than regular; 1.08 errs on the side of wrapping early.
const widthOf = (text, size, bold) =>
  ([...text].reduce((w, c) => w + (WIDTHS[c.charCodeAt(0) - 32] ?? 556), 0) * size * (bold ? 1.08 : 1)) / 1000;

function wrap(value, maxWidth, size, bold) {
  const lines = [];
  for (const paragraph of clean(value).split("\n")) {
    let line = "";
    for (let word of paragraph.split(/ +/).filter(Boolean)) {
      const next = line ? `${line} ${word}` : word;
      if (widthOf(next, size, bold) <= maxWidth) {
        line = next;
        continue;
      }
      if (line) lines.push(line);
      while (widthOf(word, size, bold) > maxWidth) {
        let cut = word.length - 1;
        while (cut > 1 && widthOf(word.slice(0, cut), size, bold) > maxWidth) cut -= 1;
        lines.push(word.slice(0, cut));
        word = word.slice(cut);
      }
      line = word;
    }
    lines.push(line);
  }
  return lines;
}

const money = (v) => Number(v || 0).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const day = (v) => {
  const d = new Date(v);
  return !v || Number.isNaN(d.getTime())
    ? "-"
    : d.toLocaleDateString("en-GB", { day: "2-digit", month: "short", year: "numeric", timeZone: "UTC" });
};
const joined = (...parts) => parts.map((p) => String(p ?? "").trim()).filter(Boolean).join(", ");

// ── the drawing surface: a list of pages, each a list of PDF operators, filled top-down ──
function canvas() {
  const pages = [[]];
  let y = PAGE.height - PAGE.margin;
  const ops = () => pages[pages.length - 1];
  return {
    pages,
    get y() { return y; },
    move(dy) { y -= dy; },
    /** Starts a new page when `height` no longer fits; returns true if it did. */
    need(height) {
      if (y - height >= PAGE.margin) return false;
      pages.push([]);
      y = PAGE.height - PAGE.margin;
      return true;
    },
    text(value, x, { size = 9, bold = false, right = false, at = y } = {}) {
      const t = clean(value);
      const left = right ? x - widthOf(t, size, bold) : x;
      const escaped = t.replace(/[\\()]/g, "\\$&");
      ops().push(`BT /${bold ? "F2" : "F1"} ${size} Tf ${left.toFixed(2)} ${at.toFixed(2)} Td (${escaped}) Tj ET`);
    },
    rule(at = y) { ops().push(`0.6 w ${PAGE.margin} ${at.toFixed(2)} m ${RIGHT} ${at.toFixed(2)} l S`); },
  };
}

function toPdf(pages) {
  const objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "", // the page tree, once the page object numbers are known
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>",
  ];
  const kids = [];
  for (const ops of pages) {
    const stream = ops.join("\n");
    const pageNo = objects.length + 1;
    kids.push(`${pageNo} 0 R`);
    objects.push(
      `<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${PAGE.width} ${PAGE.height}] /Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents ${pageNo + 1} 0 R >>`,
      `<< /Length ${stream.length} >>\nstream\n${stream}\nendstream`
    );
  }
  objects[1] = `<< /Type /Pages /Kids [${kids.join(" ")}] /Count ${kids.length} >>`;

  // Everything written is plain ASCII, so string length = byte offset.
  let body = "%PDF-1.4\n";
  const offsets = objects.map((object, i) => {
    const offset = body.length;
    body += `${i + 1} 0 obj\n${object}\nendobj\n`;
    return offset;
  });
  const xref = body.length;
  body += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n`;
  body += offsets.map((o) => `${String(o).padStart(10, "0")} 00000 n \n`).join("");
  body += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  return Buffer.from(body, "latin1");
}

// Table columns: [title, left edge, right edge, right-aligned]
const COLUMNS = [
  ["#", 40, 58, false],
  ["Service", 58, 268, false],
  ["Qty", 268, 322, true],
  ["Unit", 330, 385, false],
  ["Rate (Rs.)", 385, 455, true],
  ["GST %", 455, 490, true],
  ["Amount (Rs.)", 490, RIGHT, true],
];

/**
 * @param header  result set 1 of sp_nt_GetServicePoPdfData
 * @param items   result set 2 (at least one line)
 * @returns { buffer, totalAmount } - totalAmount is the sum of the lines including GST
 */
export function buildServicePoPdf(header, items) {
  if (!header?.po_no || !items?.length) throw new Error("Service PO PDF: no PO header or lines to print");
  const c = canvas();
  const L = PAGE.margin;

  c.move(12);
  for (const line of wrap(header.com_name || "", 330, 14, true)) { c.text(line, L, { size: 14, bold: true }); c.move(16); }
  c.text("PURCHASE ORDER", RIGHT, { size: 14, bold: true, right: true, at: PAGE.height - PAGE.margin - 12 });
  const companyAddress = joined(header.com_door_no, header.com_street, header.com_city, header.com_state, header.com_pin_code);
  for (const line of wrap(companyAddress, 330, 9)) { c.text(line, L); c.move(12); }
  if (header.com_gst) { c.text(`GSTIN: ${header.com_gst}`, L); c.move(12); }
  c.rule(); c.move(16);

  // supplier on the left, PO number and dates on the right
  const top = c.y;
  c.text("To", L, { bold: true }); c.move(12);
  const supplier = [
    header.vendor_name,
    joined(header.vendor_door_no, header.vendor_street, header.vendor_area, header.vendor_city, header.vendor_state, header.vendor_pin_code),
    header.vendor_gst ? `GSTIN: ${header.vendor_gst}` : "",
  ].filter(Boolean);
  for (const line of supplier.flatMap((s) => wrap(s, 290, 9))) { c.text(line, L); c.move(12); }
  [["PO No.", header.po_no], ["PO Date", day(header.po_date)], ["Required by", day(header.required_date)]].forEach(([label, value], i) => {
    c.text(label, 370, { bold: true, at: top - i * 13 });
    c.text(value, RIGHT, { right: true, at: top - i * 13 });
  });
  c.move(Math.max(0, c.y - (top - 40)) + 8);

  const tableHead = () => {
    c.rule(c.y + 11);
    for (const [title, x1, x2, right] of COLUMNS) c.text(title, right ? x2 : x1, { bold: true, right });
    c.rule(c.y - 5); c.move(18);
  };
  tableHead();

  let taxable = 0;
  let total = 0;
  items.forEach((item, i) => {
    const amount = Number(item.total_cost ?? Number(item.qty) * Number(item.unit_price)) || 0;
    taxable += amount;
    total += Number(item.net_cost ?? amount) || 0;
    const name = joined(item.item_name, item.specification);
    const nameLines = wrap(name, 205, 9);
    if (c.need(nameLines.length * 12 + 4)) tableHead();
    const cells = [String(i + 1), "", money(item.qty), item.unit_name ?? "", money(item.unit_price), String(Number(item.tax_pct) || 0), money(amount)];
    COLUMNS.forEach(([, x1, x2, right], col) => { if (col !== 1) c.text(cells[col], right ? x2 : x1, { right }); });
    for (const line of nameLines) { c.text(line, COLUMNS[1][1]); c.move(12); }
    c.move(4);
  });

  c.need(60);
  c.rule(c.y + 8); c.move(6);
  for (const [label, value, bold] of [["Amount", taxable, false], ["GST", total - taxable, false], ["Total (Rs.)", total, true]]) {
    c.text(label, 455, { right: true, bold });
    c.text(money(value), RIGHT, { right: true, bold });
    c.move(13);
  }

  const section = (title, value) => {
    if (!String(value ?? "").trim()) return;
    c.need(40); c.move(12);
    c.text(title, L, { bold: true }); c.move(13);
    for (const line of wrap(value, RIGHT - L, 9)) { c.need(12); c.text(line, L); c.move(12); }
  };
  section("Delivery address", header.delivery_address || companyAddress);
  section("Terms and conditions", header.terms_conditions);
  c.need(30); c.move(18);
  c.text("This is a system generated purchase order.", L, { size: 8 });

  return { buffer: toPdf(c.pages), totalAmount: total };
}
