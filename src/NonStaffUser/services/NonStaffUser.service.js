import bcrypt from "bcryptjs";
import crypto from "crypto";
import NonStaffUserRepository from "../repository/NonStaffUser.repository.js";
import { signInLink } from "../../SetAccess/signIn.link.js";
import { sendNonStaffInviteEmail, sendNonStaffLoginWhatsApp } from "../../Utils/Notify/notifyClient.js";

const SALT_ROUNDS = 10;
const PORTAL_URL = process.env.NONSTAFF_PORTAL_URL || "http://localhost:5173/nonstaff";
// Only the website of this address is used for the sign-in link (non-staff sign in on its home page); the supplier portal is served from the same one.
const LINK_SITE = process.env.NONSTAFF_PORTAL_URL || process.env.SUPPLIER_PORTAL_URL || PORTAL_URL;

function generateTempPassword() {
  // 10 URL-safe chars, e.g. "aZ3-kQ9pLm" — same scheme as the Supplier portal
  return crypto.randomBytes(8).toString("base64url").slice(0, 10);
}

class NonStaffUserService {
  static repo = new NonStaffUserRepository();

  // login_id is not accepted here — the stored procedure generates it from the designation's
  // own prefix (ED001, IA003 ...) so it can never be typed to collide with a real staff ecno.
  // See sql/165_nonstaff_login_id_designation_prefix.sql (replaced the NSU##### scheme of sql/68).
  static async createUser({ full_name, designation_sno, email, phone, created_by }) {
    console.log("Creating non-staff user:", { full_name, designation_sno, email, phone, created_by });
    if (!full_name || !designation_sno || !email) {
      throw new Error("full_name, designation_sno and email are required.");
    }

    const tempPassword = generateTempPassword();
    const password_hash = await bcrypt.hash(tempPassword, SALT_ROUNDS);

    const [login] = await this.repo.createLogin({
      full_name, designation_sno, email, phone, password_hash, created_by,
    });

    const mailResult = await sendNonStaffInviteEmail({
      to: email,
      fullName: full_name,
      designationName: login?.designation_name,
      loginId: login?.login_id,
      tempPassword,
      portalUrl: PORTAL_URL,
    });

    // Also on WhatsApp when a mobile number was given: login id and a link that opens sign-in with id + temporary password filled in. Best-effort.
    let whatsappSent = false;
    if (phone) {
      try {
        const link = signInLink({ portalUrl: new URL("/", LINK_SITE), id: login?.login_id, password: tempPassword });
        const wa = await sendNonStaffLoginWhatsApp({ to: phone, fullName: full_name, loginId: login?.login_id, link });
        whatsappSent = Boolean(wa.sent);
        if (!wa.sent) console.error(`Non-staff invite: WhatsApp to ${login?.login_id} not sent: ${wa.reason}`);
      } catch (error) {
        console.error(`Non-staff invite: WhatsApp to ${login?.login_id} not sent: ${error.message}`);
      }
    }

    return { login, emailSent: mailResult.sent, whatsappSent };
  }

  static async login({ login_id, password }) {
    if (!login_id || !password) {
      throw new Error("login_id and password are required.");
    }

    const [account] = await this.repo.findLoginById(login_id);
    if (!account || account.is_active !== "Y") {
      throw new Error("Invalid login ID or password.");
    }

    const matches = await bcrypt.compare(password, account.password_hash);
    if (!matches) {
      throw new Error("Invalid login ID or password.");
    }

    const nonstaff = {
      login_id: account.login_id,
      full_name: account.full_name,
      email: account.email,
      designation_sno: account.designation_sno,
      designation_name: account.designation_name,
      must_reset_password: account.must_reset_password === "Y",
    };

    return { must_reset_password: nonstaff.must_reset_password, nonstaff };
  }

  static async resetPassword(login_id, new_password) {
    if (!new_password || new_password.length < 6) {
      throw new Error("New password must be at least 6 characters.");
    }
    if (login_id && new_password.toUpperCase().includes(String(login_id).toUpperCase())) {
      throw new Error("Password must not contain your login ID.");
    }
    const password_hash = await bcrypt.hash(new_password, SALT_ROUNDS);
    const [result] = await this.repo.setPassword({ login_id, password_hash });
    return result;
  }

  static async listUsers() {
    return this.repo.listUsers();
  }

  // Re-derives must_reset_password from the DB (not the login response) so a
  // page refresh mid-flow can't let a first-time user skip the forced reset.
  static async getMe(login_id) {
    const [account] = await this.repo.findLoginById(login_id);
    if (!account || account.is_active !== "Y") {
      throw new Error("Account not found or inactive.");
    }
    return {
      nonstaff: {
        login_id: account.login_id,
        full_name: account.full_name,
        email: account.email,
        designation_sno: account.designation_sno,
        designation_name: account.designation_name,
      },
      must_reset_password: account.must_reset_password === "Y",
    };
  }
}

export default NonStaffUserService;
