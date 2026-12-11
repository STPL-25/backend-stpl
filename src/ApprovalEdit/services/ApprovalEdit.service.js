import ApprovalEditRepository from "../repository/ApprovalEdit.repository.js";

class ApprovalEditService {
  static ApprovalEditRepository = new ApprovalEditRepository();

  static async getHistory(entityType, entityRef) {
    return this.ApprovalEditRepository.getHistory(entityType, entityRef);
  }
}

export default ApprovalEditService;
