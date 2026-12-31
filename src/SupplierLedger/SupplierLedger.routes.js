import express from "express";
import SupplierLedgerRepository from "./SupplierLedger.repository.js";

const SupplierLedgerRouter = express.Router();

SupplierLedgerRouter.get("/", async (req, res) => {
  try {
    const ecno = req.user_ecno;
    if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });
    const { allowed, rows } = await SupplierLedgerRepository.list(ecno);
    if (!allowed) return res.status(403).json({ success: false, error: "You don't have access to Supplier Ledgers" });
    res.json({ success: true, data: rows });
  } catch (error) {
    console.error("Supplier ledgers:", error.message);
    res.status(500).json({ success: false, error: "The supplier ledgers could not be loaded" });
  }
});

// One supplier's ledger account: the header row and every dated Debit / Credit entry (sql/205).
SupplierLedgerRouter.get("/:kycSno", async (req, res) => {
  try {
    const ecno = req.user_ecno;
    if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });
    const kycSno = Number(req.params.kycSno);
    if (!Number.isInteger(kycSno) || kycSno <= 0) return res.status(400).json({ success: false, error: "Invalid supplier" });
    const { allowed, rows, entries } = await SupplierLedgerRepository.list(ecno, kycSno);
    if (!allowed) return res.status(403).json({ success: false, error: "You don't have access to Supplier Ledgers" });
    if (!rows[0]) return res.status(404).json({ success: false, error: "No ledger for this supplier" });
    res.json({ success: true, data: { ledger: rows[0], entries } });
  } catch (error) {
    console.error("Supplier ledger statement:", error.message);
    res.status(500).json({ success: false, error: "The ledger could not be loaded" });
  }
});

export default SupplierLedgerRouter;
