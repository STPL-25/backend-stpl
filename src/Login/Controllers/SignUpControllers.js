import SignUpService from "../Services/SignUpServices.js";
import { startSession, remember, forget } from "../../AuthMiddleware/rememberMe.js";

class SignUpControllers {

    static async createUser(req, res) {
        try {
            const userData = req.body;
            const result = await SignUpService.createUser('sign_up', userData);

            if (req.io) {
                req.io.emit("user:new", {
                    ecno:  userData.ecno  ?? null,
                    ename: userData.ename ?? null,
                    dept:  userData.dept  ?? null,
                });
            }

            res.status(201).json({
                success: true,
                message: "Account created. An administrator must approve it before you can sign in.",
                data: { ecno: result?.ecno ?? userData.ecno }
            });
        } catch (error) {
            const notReady = /could not find stored procedure/i.test(error.message);
            const message = notReady
                ? "Creating accounts is not set up on this database yet (sql/211_login_security.sql)."
                : error.message.replace(/^Database error:\s*/, "");
            const status = message.includes("already exists") ? 409
                : notReady ? 503
                : /^(Invalid|ECNO|Valid ECNO|That login ID)/.test(message) ? 400 : 500;
            res.status(status).json({ success: false, message, error: message });
        }
    }

    static async logUser(req, res) {
        try {
            const { ecno, sign_up_pass, remember_me } = req.body;
            if (!ecno || !sign_up_pass) {
                return res.status(400).json({ success: false, message: "ECNO and password are required" });
            }

            const result = await SignUpService.logUser(ecno, sign_up_pass);
            if (!result || result.length === 0) {
                return res.status(401).json({ success: false, message: "Invalid login ID or password", error: "Invalid login ID or password" });
            }

            // Create JWT and store it server-side in the session.
            // The client only receives HttpOnly cookies — the session's JWT is never exposed to scripts.
            await startSession(req, res, result, remember_me === true);

            req.io.to(`user:${ecno}`).emit("user_connected", { message: "User logged in" });

            // Return user data (not the token) for the frontend to display
            res.status(200).json({
                success: true,
                message: "User logged in successfully",
                data: result
            });
        } catch (error) {
            if (error.message === "PENDING_APPROVAL") {
                const message = "Your account is waiting for an administrator's approval.";
                return res.status(403).json({ success: false, message, error: message });
            }
            // One answer for a wrong password and an unknown login ID, so nobody can test which IDs exist.
            const invalid = error.message.includes("Invalid login ID");
            if (!invalid) console.error("[login] failed:", error.message);
            const message = invalid ? error.message : "Could not sign you in. Please try again.";
            res.status(invalid ? 401 : 500).json({ success: false, message, error: message });
        }
    }

    static async logoutUser(req, res) {
        req.session.destroy((err) => {
            if (err) return res.status(500).json({ success: false, message: "Logout failed" });
            res.clearCookie("sessionId");
            forget(res);
            res.json({ success: true, message: "Logged out successfully" });
        });
    }

    // Returns the current authenticated user's data (read from session-backed JWT).
    // Protected by verifyJWT — only reachable with a valid session.
    static async getMe(req, res) {
        // Opening the app starts the 30 days of "Keep me signed in" again.
        if (req.session?.remember) remember(req, res, req.user);
        res.json({ success: true, data: req.user });
    }

    // User Home Org screen: each user's fixed company/division/branch/department, separate from Role Approval scope.
    static async getHomeOrgList(req, res) {
        try {
            const data = await SignUpService.getHomeOrgList();
            res.status(200).json({ success: true, data: data.users, departments: data.departments });
        } catch (error) {
            res.status(500).json({ success: false, message: error.message });
        }
    }

    static async setHomeOrg(req, res) {
        try {
            const data = await SignUpService.setHomeOrg(req.body);
            res.status(200).json({ success: true, message: "Home organisation saved. The user must log in again to pick it up.", data });
        } catch (error) {
            // the SP throws 593xx with a message meant to be shown as it is
            const msg = String(error.message || "").replace(/^Database error:\s*/, "");
            res.status(400).json({ success: false, message: msg });
        }
    }

    static async setOfficialMail(req, res) {
        try {
            const data = await SignUpService.setOfficialMail(req.body);
            res.status(200).json({ success: true, message: "Official mail ID saved.", data });
        } catch (error) {
            const msg = String(error.message || "").replace(/^Database error:\s*/, "");
            res.status(400).json({ success: false, message: msg });
        }
    }

    static async getAllUsers(req, res) {
        try {
            const result = await SignUpService.getAllUsers();
            res.status(200).json({ success: true, message: "Users fetched successfully", data: result });
        } catch (error) {
            res.status(500).json({ success: false, message: error.message });
        }
    }
}

export default SignUpControllers;
