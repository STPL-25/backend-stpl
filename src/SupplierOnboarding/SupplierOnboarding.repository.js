import mssql from "mssql";
import { initializeDatabase } from "../Dbconnections/Dbconnections.js";

let mssqlPool = await initializeDatabase();

/**
 * Errors 58751-58770 (sql/164) are written for the person who sees them ("Choose at least one company for this supplier.") so they
 * come back as `userFacing` errors with a status. Anything else is a real fault and stays an ordinary Error.
 */
function translate(error) {
  const n = error?.number;
  if (n >= 58751 && n <= 58770) {
    const err = new Error(error.message);
    err.userFacing = true;
    err.dbNumber = n;
    err.status = n === 58760 ? 404 : n === 58761 || n === 58762 ? 409 : n === 58756 ? 403 : 400;
    return err;
  }
  return error;
}

async function run(proc, inputs) {
  try {
    const request = mssqlPool.request();
    for (const [name, [type, value]] of Object.entries(inputs)) request.input(name, type, value);
    return (await request.execute(proc)).recordsets;
  } catch (error) {
    throw translate(error);
  }
}

const json = (obj) => [mssql.NVarChar(mssql.MAX), JSON.stringify(obj)];

class SupplierOnboardingRepo {
  /** @returns {{link: object, companies: object[]}} */
  async create({ recipient, channel, supplierName, note, companies, validDays, createdBy, hierarchy }) {
    const [link, comps] = await run("sp_nt_SupplierOnboardingLinkCreate", {
      jsonInput: json({
        recipient, channel, supplier_name: supplierName ?? null, note: note ?? null, companies,
        valid_days: validDays, created_by: createdBy, hierarchy,
      }),
    });
    return { link: link[0], companies: comps };
  }

  /** @returns {{link: object|undefined, companies: object[]}} link is undefined when there is no such link */
  async open(linkSno, markOpened = false) {
    const [link, companies] = await run("sp_nt_SupplierOnboardingLinkOpen", {
      link_sno: [mssql.Int, linkSno],
      mark_opened: [mssql.Bit, markOpened ? 1 : 0],
    });
    return { link: link?.[0], companies: companies ?? [] };
  }

  markSent(linkSno, sent, note) {
    return run("sp_nt_SupplierOnboardingLinkMarkSent", {
      link_sno: [mssql.Int, linkSno],
      sent: [mssql.Bit, sent ? 1 : 0],
      note: [mssql.NVarChar(300), note ?? null],
    });
  }

  /** Fresh expiry for a link that is not spent / cancelled. @returns {{link: object, companies: object[], recipient: object}} */
  async renew(linkSno, validDays) {
    const [link, companies, who] = await run("sp_nt_SupplierOnboardingLinkRenew", {
      link_sno: [mssql.Int, linkSno],
      valid_days: [mssql.Int, validDays],
    });
    return { link: link[0], companies, recipient: who[0] };
  }

  async revoke(linkSno, revokedBy) {
    const [row] = await run("sp_nt_SupplierOnboardingLinkRevoke", {
      link_sno: [mssql.Int, linkSno],
      revoked_by: [mssql.VarChar(50), String(revokedBy ?? "").slice(0, 50)],
    });
    return row[0];
  }

  /** The Send Link screen's history, scoped to what `hierarchy` may see (plus the caller's own links). */
  async list({ ecno, hierarchy }) {
    const [rows] = await run("sp_nt_SupplierOnboardingLinkList", { jsonInput: json({ ecno, hierarchy }) });
    return rows.map((r) => ({ ...r, companies: safeJson(r.companies) }));
  }
}

function safeJson(text) {
  try {
    return text ? JSON.parse(text) : [];
  } catch {
    return [];
  }
}

export default SupplierOnboardingRepo;
