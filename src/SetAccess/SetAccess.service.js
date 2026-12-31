import bcrypt from "bcryptjs";
import SetAccessRepository from "./SetAccess.repository.js";
import { readToken, signatureMatches } from "./setAccess.token.js";

const SALT_ROUNDS = 10;
const MIN_LENGTH = 6; // the same rule as the portals' own change-password screens
const GONE = "This link cannot be used. It has expired or has already been used. Please ask our purchase team for help.";

function userError(message, status = 400) {
  const err = new Error(message);
  err.userFacing = true;
  err.status = status;
  return err;
}

class SetAccessService {
  static repo = new SetAccessRepository();

  /** The account behind a usable link. Every unusable link gets the same answer. */
  static async resolve(token) {
    const parsed = readToken(token);
    if (!parsed || parsed.expiresAt.getTime() < Date.now()) throw userError(GONE, 410);
    const account = await this.repo.findAccount(parsed.kind, parsed.id);
    if (!account || account.is_active !== "Y" || !signatureMatches(parsed, account.password_hash)) throw userError(GONE, 410);
    return { parsed, account };
  }

  static async open(token) {
    const { parsed, account } = await this.resolve(token);
    return { account_type: parsed.kind, login: account.login, name: account.name, expires_at: parsed.expiresAt };
  }

  static async save(token, password) {
    const { parsed, account } = await this.resolve(token);
    if (typeof password !== "string" || password.length < MIN_LENGTH || password.length > 72) {
      throw userError(`The password must be ${MIN_LENGTH} to 72 characters.`, 422);
    }
    if (password.toUpperCase().includes(String(account.login).toUpperCase())) {
      throw userError(`The password must not contain your ${parsed.kind === "supplier" ? "supplier code" : "login ID"}.`, 422);
    }
    await this.repo.setPassword(parsed.kind, account, await bcrypt.hash(password, SALT_ROUNDS));
    return { account_type: parsed.kind, login: account.login };
  }
}

export default SetAccessService;
