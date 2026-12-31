import mssql from "mssql";
import { initializeDatabase } from "../Dbconnections/Dbconnections.js";

const mssqlPool = await initializeDatabase();

/** Permission ids from dbo.permissions. */
export const PERMISSION = { VIEW: 2, CREATE: 3, EDIT: 4, DELETE: 5 };

const signedInUser = (req) => (Array.isArray(req.user) ? req.user[0] : req.user) ?? {};

/** Does the signed-in user hold `permissionId` on the screen `comp`? Same grants the sidebar uses (nt_user_permissions_json). */
export async function hasScreenPermission(user, comp, permissionId) {
  if (user?.ecno) {
    const result = await mssqlPool.request()
      .input("ecno", mssql.VarChar(20), user.ecno)
      .input("screen_comp", mssql.VarChar(100), comp)
      .input("permission_id", mssql.Int, permissionId)
      .execute("sp_nt_HasScreenPermission");
    return Boolean(result.recordset?.[0]?.has_permission);
  }
  if (!user?.login_id) return false;
  // Non-staff users have no ecno, which sp_nt_HasScreenPermission needs.
  const result = await mssqlPool.request()
    .input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify({ ecno: user.login_id }))
    .execute("sp_nt_GetUserScreensAndPermissionsJson");
  return (result.recordset ?? []).some((row) =>
    String(row.comp).toLowerCase() === comp.toLowerCase() && Number(row.permission_id) === permissionId);
}

/**
 * Route guard: the caller must hold at least one of the [comp, permissionId] grants. `grants` may also be a function of the
 * request. Mount after verifyJWT. Fails closed: a failed lookup is a 500, never a pass.
 */
export const requireAnyScreen = (grants) => async (req, res, next) => {
  try {
    const user = signedInUser(req);
    for (const [comp, permissionId] of typeof grants === "function" ? grants(req) : grants) {
      if (await hasScreenPermission(user, comp, permissionId)) return next();
    }
    const message = "You do not have permission to do this.";
    return res.status(403).json({ success: false, message, error: message });
  } catch (error) {
    console.error("[requireScreen] permission check failed:", error.message);
    const message = "Could not check your permissions. Please try again.";
    return res.status(500).json({ success: false, message, error: message });
  }
};

export const requireScreen = (comp, permissionId) => requireAnyScreen([[comp, permissionId]]);

/** Each master has its own access row, "masters.<master key>" (sql/151). */
export const requireMaster = (permissionId, masterField) =>
  requireAnyScreen((req) => [[`masters.${masterField ?? req.params.masterField}`, permissionId]]);

/** A user may read their own record; anyone else's needs `permissionId` on `comp`. */
export const requireSelfOrScreen = (param, comp, permissionId) => {
  const guard = requireScreen(comp, permissionId);
  return (req, res, next) => {
    const own = String(req.user_ecno ?? "").trim().toLowerCase();
    return own && own === String(req.params[param]).trim().toLowerCase() ? next() : guard(req, res, next);
  };
};
