import bcrypt from "bcryptjs";
import SignUpRepo from "../Repository/SignUpRepo.js";

const SALT_ROUNDS = 10;
const MIN_PASSWORD = 8;
const MAX_PASSWORD = 72; // bcrypt ignores anything longer
const isHash = (value) => /^\$2[aby]\$\d{2}\$.{53}$/.test(value ?? "");
// Compared against when the login ID does not exist, so that answer takes as long as a wrong password.
const DUMMY_HASH = bcrypt.hashSync("no such account", SALT_ROUNDS);
const isOfficialMail = (value) => value.length <= 200 && /^[^\s@<>"',;]+@[^\s@<>"',;]+\.[^\s@<>"',;]+$/.test(value);
const invalidLogin = () => new Error("Invalid login ID or password");

class SignUpService {
  static signUpRepository = new SignUpRepo();

  static async createUser(masterField, userData) {
    try {
      if (!userData) throw new Error("User data is required");
      if (!userData.ecno) throw new Error("ECNO is required");

      const isUserExists = await this.#isUserExists(userData.ecno);
      if (isUserExists) throw new Error("User already exists. Please login.");

      const password = String(userData.sign_up_pass ?? "");
      if (password.length < MIN_PASSWORD || password.length > MAX_PASSWORD) {
        throw new Error(`Invalid password: use ${MIN_PASSWORD} to ${MAX_PASSWORD} characters.`);
      }
      if (userData.con_sign_up_pass !== undefined && String(userData.con_sign_up_pass) !== password) {
        throw new Error("Invalid password: the two passwords do not match.");
      }

      const officialMail = String(userData.official_mail ?? "").trim();
      if (!isOfficialMail(officialMail)) {
        throw new Error("Invalid official mail ID: enter an address like name@company.com.");
      }

      return await this.signUpRepository.createAccount({
        ecno: String(userData.ecno).trim(),
        sign_up_cug: userData.sign_up_cug,
        official_mail: officialMail,
        password_hash: await bcrypt.hash(password, SALT_ROUNDS),
      });
    } catch (error) {
      throw error;
    }
  }

  static async #isUserExists(ecno) {
    if (!ecno || typeof ecno !== "string") throw new Error("Valid ECNO is required");
    return await this.signUpRepository.isUserExists(ecno.trim());
  }

  static async #plainTextLogin(ecno, sign_up_pass) {
    try {
      return await this.signUpRepository.logInUser("log_in", ecno, sign_up_pass);
    } catch (error) {
      if (error.message.includes("does not exist")) throw invalidLogin();
      throw error;
    }
  }

  static async logUser(ecno, sign_up_pass) {
    if (typeof ecno !== "string" || typeof sign_up_pass !== "string") throw invalidLogin();
    const id = ecno.trim();
    const account = await this.signUpRepository.getLoginAccount(id);

    // sql/211 is not on this database yet: passwords are still plain text and checked inside sp_nt_Login.
    if (account === undefined) return await this.#plainTextLogin(id, sign_up_pass);

    if (!isHash(account?.sign_up_pass)) {
      // A password saved before hashing. Check it the old way once, then replace it with its hash.
      const rows = account ? await this.#plainTextLogin(id, sign_up_pass) : [];
      if (!account) await bcrypt.compare(sign_up_pass, DUMMY_HASH);
      if (!rows?.length) throw invalidLogin();
      try {
        await this.signUpRepository.setPasswordHash(id, await bcrypt.hash(sign_up_pass, SALT_ROUNDS));
      } catch (error) {
        console.error("[login] could not store the password hash:", error.message);
      }
      return rows;
    }

    if (!(await bcrypt.compare(sign_up_pass, account.sign_up_pass))) throw invalidLogin();
    // Said only to someone who knows the password.
    if (account.is_active === "P") throw new Error("PENDING_APPROVAL");
    if (account.is_active !== "Y") throw invalidLogin();
    const { sign_up_pass: _hash, is_active: _active, ...user } = account;
    return [user];
  }

  static async getHomeOrgList() {
    const list = await this.signUpRepository.getHomeOrgList();
    let mails;
    try {
      mails = new Map((await this.signUpRepository.getOfficialMails()).map((r) => [r.ecno, r.official_mail]));
    } catch (error) {
      if (!/could not find stored procedure/i.test(error.message)) throw error;
      return list; // sql/217 not applied: the screen hides the mail column
    }
    return { ...list, users: list.users.map((u) => ({ ...u, official_mail: mails.get(u.ecno) ?? "" })) };
  }

  /** An empty address clears it. */
  static async setOfficialMail(body) {
    if (!body?.ecno) throw new Error("ECNO is required");
    const official_mail = String(body.official_mail ?? "").trim();
    if (official_mail && !isOfficialMail(official_mail)) {
      throw new Error("Invalid official mail ID: enter an address like name@company.com.");
    }
    return await this.signUpRepository.setOfficialMail({ ecno: body.ecno, official_mail });
  }

  static async setHomeOrg(body) {
    if (!body?.ecno) throw new Error("ECNO is required");
    if (!body?.dept_sno) throw new Error("Pick a department.");
    return await this.signUpRepository.setHomeOrg(body);
  }

  static async getAllUsers() {
    return await this.signUpRepository.getAllUsers();
  }
}

export default SignUpService;
