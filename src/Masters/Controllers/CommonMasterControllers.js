import CommonMasterServices from "../Services/CommonMasterServices.js";
import { validateMasterCreate, validateMasterUpdate, canonicalMasterName } from "../validation/masterValidation.js";
import { findCompanyConflicts } from "../validation/companyRules.js";
import { AUTO_CODE_MASTERS, assignAutoCodes, runExclusive } from "../validation/autoCodes.js";

// A company's GSTIN, name and prefix each identify one company. Checked against EVERY active company
// (not just the caller's org scope), and - for an Excel import - against the earlier rows of the same file.
// `ownSno` is the company being edited, so it does not clash with itself.
const companyConflictErrors = async (body, ownSno = null) => {
  const pool = [...(await CommonMasterServices.getAllCompaniesUnscoped())];
  const rows = Array.isArray(body) ? body : [body];
  const errors = [];
  rows.forEach((row, index) => {
    for (const conflict of findCompanyConflicts(row, pool, ownSno)) {
      errors.push(rows.length > 1 ? `Row ${index + 1}: ${conflict.message}` : conflict.message);
    }
    pool.push({ com_sno: `new-${index}`, com_name: row?.com_name, com_prefix: row?.com_prefix, add_gst: row?.add_gst });
  });
  return errors;
};

// Some stored procedures (e.g. sp_nt_CreateProductRecord) report a rejected
// save as a normal recordset — rows with Status/Stat = 'Failed' plus an
// ErrorMessage — instead of raising an error. Without this check the
// controller sees a non-empty recordset and answers 201 "created successfully".
const extractSpFailure = (data) => {
  if (!Array.isArray(data)) return null;
  const failed = data.filter((row) => {
    const flag = row?.Status ?? row?.status ?? row?.Stat;
    return typeof flag === "string" && flag.toLowerCase() === "failed";
  });
  if (failed.length === 0) return null;
  const messages = failed
    .map((row) => row.ErrorMessage ?? row.errorMessage ?? row.Message ?? row.message)
    .filter(Boolean);
  return [...new Set(messages)].join("; ") || "The save was rejected by the database.";
};

class CommonMasterControllers {
  static async getAllMasterData(req, res) {
    try {
      const { masterField } = req.params;
      const data = await CommonMasterServices.getAllCommonMasters(masterField, req.hierarchyJson);
      res.json({
        success: true,
        data: data,
        masterField: masterField,
      });
    } catch (error) {
      res.status(500).json({
        success: false,
        error: error.message,
      });
    }
  }

  static async getMasterDataById(req, res) {
    try {
      const { id, masterField } = req.params;
      const data = await CommonMasterServices.getCommonMasterById(
        id,
        masterField
      );

      if (!data || data.length === 0) {
        return res.status(404).json({
          success: false,
          error: "Master data not found",
        });
      }

      res.json({
        success: true,
        data: data,
      });
    } catch (error) {
      res.status(500).json({
        success: false,
        error: error.message,
      });
    }
  }

  static async createMasterData(req, res) {
    try {
      const { masterField } = req.params;

      // Required-field enforcement — a form (or a direct API call) that
      // omits mandatory fields is rejected here, before any stored
      // procedure runs. The UI can be bypassed; this cannot.
      const { valid, errors } = validateMasterCreate(masterField, req.body);
      if (!valid) {
        return res.status(422).json({
          success: false,
          error: errors.join("; "),
          fields: errors,
        });
      }

      if (masterField === "CompanyMaster") {
        const clashes = await companyConflictErrors(req.body);
        if (clashes.length > 0) {
          return res.status(422).json({ success: false, error: clashes.join("; "), fields: clashes });
        }
      }

      // Code / prefix fields of these masters are never typed: the server generates them (see
      // validation/autoCodes.js). Read-codes -> generate -> insert runs one request at a time per master,
      // so two simultaneous saves cannot be handed the same code.
      const autoCode = AUTO_CODE_MASTERS[masterField];
      const createWithCodes = async () => {
        if (autoCode) {
          const existing = await CommonMasterServices.getExistingCodes(autoCode.table, autoCode.column);
          const problem = assignAutoCodes(masterField, req.body, existing);
          if (problem) return { problem };
        }
        return { data: await CommonMasterServices.createCommonMaster(masterField, req.body) };
      };
      const outcome = autoCode ? await runExclusive(masterField, createWithCodes) : await createWithCodes();
      if (outcome.problem) {
        return res.status(422).json({ success: false, error: outcome.problem });
      }
      const { data } = outcome;

      // A 201 must mean a row actually exists now. If the stored procedure
      // returned no recordset (e.g. it no-opped on a payload it didn't like
      // instead of raising an error), that is a failure, not a success —
      // telling the user "created successfully" here would be a lie.
      const spFailure = extractSpFailure(data);
      if (spFailure) {
        return res.status(422).json({ success: false, error: spFailure });
      }

      const created = Array.isArray(data) ? data.length > 0 : Boolean(data);
      if (!created) {
        return res.status(500).json({
          success: false,
          error: `${masterField} was not created — the database returned no record.`,
        });
      }

      req.io?.emit("master:updated", { masterField, action: "created" });

      res.status(201).json({
        success: true,
        data: data,
        message: `${masterField} created successfully`,
      });
    } catch (error) {
      console.log(error)
      res.status(500).json({ success: false, error: error.message });
    }
  }

  static async updateMasterData(req, res) {
    try {
      const { id, masterField } = req.params;

      // Same field rules as create (PAN / GSTIN / TAN / CIN / pincode ...). Only masters that have
      // format rules are checked; the rest go straight through as before.
      const { valid, errors } = validateMasterUpdate(masterField, req.body);
      if (!valid) {
        return res.status(422).json({ success: false, error: errors.join("; "), fields: errors });
      }
      if (canonicalMasterName(masterField) === "CompanyMaster") {
        const clashes = await companyConflictErrors(req.body, id);
        if (clashes.length > 0) {
          return res.status(422).json({ success: false, error: clashes.join("; "), fields: clashes });
        }
      }

      const data = await CommonMasterServices.updateCommonMaster(
        id,
        masterField,
        req.body
      );

      if (!data) {
        return res.status(404).json({
          success: false,
          error: "Master data not found",
        });
      }

      const spFailure = extractSpFailure(data);
      if (spFailure) {
        return res.status(422).json({ success: false, error: spFailure });
      }

      req.io?.emit("master:updated", { masterField, action: "updated" });

      res.json({
        success: true,
        data: data,
        message: `${masterField} updated successfully`,
      });
    } catch (error) {
      res.status(500).json({
        success: false,
        error: error.message,
      });
    }
  }

  static async deleteMasterData(req, res) {
    try {
      const { id, masterField } = req.params;
      const result = await CommonMasterServices.deleteCommonMaster(
        id,
        masterField
      );

      if (!result) {
        return res.status(404).json({
          success: false,
          error: "Master data not found",
        });
      }

      req.io?.emit("master:updated", { masterField, action: "deleted" });

      res.json({
        success: true,
        message: `${masterField} deleted successfully`,
      });
    } catch (error) {
      res.status(500).json({
        success: false,
        error: error.message,
      });
    }
  }
  static async getAllMasterDataByHierarchy(req, res) {
    try {
      const data = await CommonMasterServices.getAllMasterDataByHierarchy(
        req.body
      );
      res.json({
        success: true,
        data: data,
      });
    } catch (error) {
      res.status(500).json({
        success: false,
        error: error.message,
      });
    }
  }

  // Keyword search for the product pickers. Body: { q?: string, limit?: number (1-100, default 50), ids?: (string|number)[],
  // includeServices?: true (PR page only: also list the active services, value 'S<service_sno>') }.
  // Responds { success, data: { items: [{label, value, prod_code, uom_sno, uom_name, prod_uom_con_uom_sno}], total } }.
  static async searchProductOptions(req, res) {
    try {
      const { q, limit, ids, includeServices } = req.body ?? {};
      const data = await CommonMasterServices.searchProductOptions({ q, limit, ids, includeServices: includeServices === true });
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  // Keyword search for the Product form's HSN picker. Body: { q?: string (words are matched against the description, or the
  // start of the code), limit?: number (1-100, default 50) }.
  // Responds { success, data: { items: [{label, value: hsn_code, hsn_code, hsn_description, gst_rate, rate_basis}], total } }.
  static async searchHsnOptions(req, res) {
    try {
      const { q, limit } = req.body ?? {};
      const data = await CommonMasterServices.searchHsnOptions({ q, limit });
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  static async getRequiredMasterForOptions(req, res) {
    try {
      const data = await CommonMasterServices.getRequiredMasterForOptions(
        req.body.masterFields,
        req.hierarchyJson
      );

      res.json({
        success: true,
        data: data,
      });
    } catch (error) {
      res.status(500).json({
        success: false,
        error: error.message,
      });
    }
  }

}

export default CommonMasterControllers;
