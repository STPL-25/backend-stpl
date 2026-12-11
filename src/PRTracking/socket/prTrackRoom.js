// PR Tracking live-update room: pr:track:<pr_no> (pr:track:updated, fired along PR -> Quotation -> PO -> Dispatch ->
// Gate Entry -> GRN -> Inventory). Keyed per pr_no so a tracking page doesn't have to filter a firehose.
//
// A socket joins only when its user may open that PR's timeline (sql/189: requester, org access covers it, or in
// the PR's approval chain) — the same rule as GET /api/pr_tracking/getTimeline — so live updates can't be used to
// watch a PR the detail panel would refuse. Any error means "not joined" (fail closed).
//
// Kept out of index.js so the guard can be unit-tested without starting the server.
export function registerPrTrackRoom(socket, { ecno, notifyKey, hierarchyReady, getHierarchyJson, checkPrAccess, log = console.error }) {
  // pr_nos this socket currently wants: a leave that arrives while the access check is still running must win
  const wanted = new Set();

  socket.on("join-pr-track", async (pr_no) => {
    if (!pr_no || typeof pr_no !== "string") return;
    wanted.add(pr_no);
    try {
      // staff: the hierarchy resolved once per connection; non-staff have no ecno, so theirs is looked up by login_id
      const hierarchy = ecno ? (socket.hierarchy ?? (await hierarchyReady)) : await getHierarchyJson(notifyKey);
      const access = await checkPrAccess({ pr_no, ecno: notifyKey, hierarchy });
      if (access?.allowed && wanted.has(pr_no)) socket.join(`pr:track:${pr_no}`);
    } catch (err) {
      log(`[pr-track] join refused for ${notifyKey} / ${pr_no}:`, err.message);
    }
  });

  socket.on("leave-pr-track", (pr_no) => {
    if (!pr_no || typeof pr_no !== "string") return;
    wanted.delete(pr_no);
    socket.leave(`pr:track:${pr_no}`);
  });
}
