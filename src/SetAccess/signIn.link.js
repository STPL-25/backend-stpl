/**
 * The sign-in link sent on WhatsApp to a new supplier / non-staff user: it opens the portal's login page with the ID and the
 * temporary password already filled in. Both sit after # (never sent to a server or written to an access log) and the page removes
 * them from the address bar once read. Encoded, not encrypted: whoever holds the link can sign in until the password is changed.
 */
export function signInLink({ portalUrl, id, password }) {
  const url = new URL(portalUrl);
  url.hash = `l=${Buffer.from(JSON.stringify({ i: String(id), p: String(password) })).toString("base64url")}`;
  return url.toString();
}
