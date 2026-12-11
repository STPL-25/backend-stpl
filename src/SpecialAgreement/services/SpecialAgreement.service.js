import SpecialAgreementRepository from "../repository/SpecialAgreement.repository.js";

// The list SP returns items/history as JSON text columns (FOR JSON) - parse once here.
function parseJson(value, fallback) {
  if (value === null || value === undefined || value === "") return fallback;
  try {
    return JSON.parse(value);
  } catch {
    return fallback;
  }
}

function parseRow(row) {
  const { items_json, history_json, ...rest } = row;
  return { ...rest, items: parseJson(items_json, []), history: parseJson(history_json, []) };
}

class SpecialAgreementService {
  static repo = new SpecialAgreementRepository();

  static create(payload) { return this.repo.create(payload); }
  static update(payload) { return this.repo.update(payload); }
  static approve(payload) { return this.repo.approve(payload); }
  static async list(filters) { return (await this.repo.list(filters)).map(parseRow); }
  // scope { view: 'all', hierarchy } = every agreement the user is involved in (Pending / Approved / Rejected, with bucket +
  // awaiting_me) - sql/181; without it, only what is waiting on them.
  static async listForApproval(ecno, scope) {
    const filters = scope?.view === "all" ? { view: "all", ecno, hierarchy: scope.hierarchy ?? [], limit: 300 } : { approver_ecno: ecno };
    return (await this.repo.list(filters)).map(parseRow);
  }
  static async prOptions(payload) {
    return (await this.repo.prOptions(payload)).map(({ agreements_json, ...rest }) => ({ ...rest, agreements: parseJson(agreements_json, []) }));
  }
  static async applyToPR(payload) {
    const rows = await this.repo.applyToPR(payload);
    return parseJson(rows?.[0]?.groups_json, []);
  }
  static async getRate(prod_sno, on_date) {
    const rows = await this.repo.getRate({ prod_sno, on_date });
    return rows?.[0] ?? null;
  }
}

export default SpecialAgreementService;
