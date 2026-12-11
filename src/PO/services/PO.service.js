import PORepository from "../repository/PO.repository.js";

class POService {
  static PORepository = new PORepository();

  static async getPoRecords(ecno, hierarchyJson, options) {
    return this.PORepository.getPoRecords(ecno, hierarchyJson, options);
  }

  static async approvePo(approvalData) {
    return this.PORepository.approvePo(approvalData);
  }

  static async approverEditQuotation(editData) {
    return this.PORepository.approverEditQuotation(editData);
  }
}

export default POService;
