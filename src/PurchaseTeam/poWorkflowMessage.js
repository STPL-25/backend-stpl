// One wording for "no Purchase Order approval workflow" so the quotation save, the RFQ guard and the Purchase
// screen banner all tell the buyer the same thing and the same fix.
export function poWorkflowMissingMessage(scopeLabel) {
  const where = scopeLabel ? ` for ${scopeLabel}` : " for this company / division / branch / department";
  return (
    `No active Purchase Order approval workflow is configured${where}, so a quotation cannot be raised yet. ` +
    "Ask an administrator to add one (Approval Workflow screen, entity type Purchase Order) and try again."
  );
}
