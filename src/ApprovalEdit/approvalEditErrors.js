// Shared by every "approver edit" endpoint (sql/185+). The edit procedures THROW numbered 52xxx / 523xx errors for
// things the user can fix (stage not allowed to edit, nothing changed, a line total too large ...). Those keep their
// message and are flagged `userFacing` so the controller answers 400 instead of 500.
export const BUSINESS_ERROR_MIN = 52000;
export const BUSINESS_ERROR_MAX = 53000;

export function sqlErrorNumber(error) {
  return error?.number ?? error?.originalError?.info?.number;
}

/** A user-facing Error for a SQL business error, or null when the error is something else. */
export function toUserFacingError(error) {
  const number = sqlErrorNumber(error);
  if (number >= BUSINESS_ERROR_MIN && number < BUSINESS_ERROR_MAX) {
    const businessError = new Error(error?.originalError?.message || error.message);
    businessError.userFacing = true;
    businessError.sqlNumber = number;
    return businessError;
  }
  return null;
}
