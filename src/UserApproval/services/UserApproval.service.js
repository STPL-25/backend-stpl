import UserApprovalRepository from "../repository/UserApproval.repository.js";

class UserApprovalService {
  static userMasterRepo = new UserApprovalRepository();

  static async getUserIdentitiesInScope(hierarchy) {
    return this.userMasterRepo.getUserIdentitiesInScope(hierarchy);
  }

  static async getAllCompanyByHierarchy() {
    return this.userMasterRepo.getAllCompanyByHierarchy();
  }

  static async getAllDepartments() {
    return this.userMasterRepo.getAllDepartments();
  }

  static async getScreensWithGroups() {
    return this.userMasterRepo.getScreensWithGroups();
  }

  static async getPermissionDetails(userId) {
    return this.userMasterRepo.getPermissionDetails(userId);
  }

  /* DEPRECATED — replaced by the JSON-column based methods below.
  static async saveUserPermissions(permissionData) {
    return this.userMasterRepo.saveUserPermissions(permissionData);
  }

  static async getUserPermissionsById(userId) {
    return this.userMasterRepo.getUserPermissionsById(userId);
  }
  */

  /* DEPRECATED — replaced by getUserScreensAndPermissionsJson below.
  static async getUserScreensAndPermissions(ecno) {
    return this.userMasterRepo.getUserScreensAndPermissions(ecno);
  }
  */

  static async getUserScreensAndPermissionsJson({ ecno, loginId } = {}) {
    return this.userMasterRepo.getUserScreensAndPermissionsJson({ ecno, loginId });
  }

  static async saveUserPermissionsJson(data) {
    const saved = await this.userMasterRepo.saveUserPermissionsJson(data);
    if (data.user_id) await this.userMasterRepo.approveSignUp(data.user_id);
    return saved;
  }

  static async getUserPermissionsJsonById(userId) {
    return this.userMasterRepo.getUserPermissionsJsonById(userId);
  }

  static async updateUserPermissionsJson(userId, data) {
    const updated = await this.userMasterRepo.updateUserPermissionsJson(userId, data);
    if (updated && userId?.userId) await this.userMasterRepo.approveSignUp(userId.userId);
    return updated;
  }

  static async deleteUserPermissionsJson(userId) {
    return this.userMasterRepo.deleteUserPermissionsJson(userId);
  }
}

export default UserApprovalService;
