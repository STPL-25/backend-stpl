import CommonMasterRepo from "../Repository/CommonMasterRepo.js";
import HierarchyMasterRepo from "../Repository/HierarchyMasterRepo.js";
class CommonMasterServices {
    static commonMasterRepository = new CommonMasterRepo();
    static hierarchyMasterRepository = new HierarchyMasterRepo();

    static async getAllCommonMasters(masterField, hierarchyJson) {
        return this.commonMasterRepository.getAllCommonMasters(masterField, hierarchyJson);
    }

    static async getAllCompaniesUnscoped() {
        return this.commonMasterRepository.getAllCompaniesUnscoped();
    }

    static async getExistingCodes(table, column) {
        return this.commonMasterRepository.getExistingCodes(table, column);
    }

    static async getCommonMasterById(id, masterField) {
        return this.commonMasterRepository.getCommonMasterById(id, masterField);
    }

    static async createCommonMaster(masterField, data) {
        return this.commonMasterRepository.createCommonMaster(masterField, data);
    }

    static async updateCommonMaster(id, masterField, data) {
        return this.commonMasterRepository.updateCommonMaster(id, masterField, data);
    }

    static async deleteCommonMaster(id, masterField) {
        return this.commonMasterRepository.deleteCommonMaster(id, masterField);
    }
    static async getAllMasterDataByHierarchy(data) {
        return this.hierarchyMasterRepository.getAllHierarchyData(data);
    }
    static async searchProductOptions(params) {
        return this.commonMasterRepository.searchProductOptions(params);
    }
    static async searchHsnOptions(params) {
        return this.commonMasterRepository.searchHsnOptions(params);
    }
    static async getRequiredMasterForOptions(data, hierarchyJson) {
        return this.commonMasterRepository.getRequiredMasterForOptions(data, hierarchyJson);
    }
}
export default CommonMasterServices;
