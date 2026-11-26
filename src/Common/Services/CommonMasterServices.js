import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";
let mssqlPool = await initializeDatabase();

class CommonMasterServices {
    
    static extractValue(field) {
        if (field && typeof field === 'object' && field.hasOwnProperty('value')) {
            return field.value;
        }
        return field;
    }
   static async getBasicDetailsEmployee(masterField = {}) {
    // sp_nt_GetBasicDetailsEmployee: ename and ecno, optionally of one ecno
    const request = mssqlPool.request();
    const hasEcno = masterField.ecno && masterField.ecno.length > 0;
    request.input('ecno', mssql.NVarChar(106), hasEcno ? this.extractValue(masterField.ecno) : null);

    const result = await request.execute('sp_nt_GetBasicDetailsEmployee');

    // Return the result directly since we're selecting specific fields
    return result.recordset.map(row => ({
        ename: row.ename,
        ecno: row.ecno
    }));
}
    // Get all basic details with optional filters
    static async getBasicDetailsByFields(masterField = {}) {
        try {
            // sp_nt_GetCompanyBasicDetails: every filter optional; the names are matched as "contains" inside the procedure
            const pick = (field) => (field ? CommonMasterServices.extractValue(field) : null);
            const request = mssqlPool.request();
            request.input('com_sno', mssql.Int, pick(masterField.com_sno));
            request.input('div_sno', mssql.Int, pick(masterField.div_sno));
            request.input('brn_sno', mssql.Int, pick(masterField.brn_sno));
            request.input('dept_sno', mssql.Int, pick(masterField.dept_sno));
            request.input('com_name', mssql.NVarChar(100), pick(masterField.com_name));
            request.input('div_name', mssql.NVarChar(100), pick(masterField.div_name));
            request.input('brn_name', mssql.NVarChar(100), pick(masterField.brn_name));
            request.input('dept_name', mssql.NVarChar(100), pick(masterField.dept_name));
            request.input('div_type', mssql.NVarChar(100), pick(masterField.div_type));
            request.input('limit', mssql.Int, masterField.limit ? parseInt(CommonMasterServices.extractValue(masterField.limit)) : null);

            const result = await request.execute('sp_nt_GetCompanyBasicDetails');
            
            // Transform data to structured format
            return CommonMasterServices.transformToStructuredData(result.recordset);
            
        } catch (error) {
            console.error('Database Error:', error);
            throw new Error(`Database error: ${error.message}`);
        }
    }

    // Helper method to transform data into structured format
    static transformToStructuredData(rows) {
        if (!rows || rows.length === 0) {
            return {
                companies: [],
                divisions: [],
                branches: [],
                departments: [],
               
            };
        }

        // Extract unique companies
        const companiesMap = new Map();
        rows.forEach(row => {
            if (row.com_sno && row.com_name && !companiesMap.has(row.com_sno)) {
                companiesMap.set(row.com_sno, {
                    value: row.com_sno,
                    label: row.com_name,
                });
            }
        });

        // Extract unique divisions
        const divisionsMap = new Map();
        rows.forEach(row => {
            if (row.div_sno && row.div_name && !divisionsMap.has(row.div_sno)) {
                divisionsMap.set(row.div_sno, {
                    value: row.div_sno,
                    label: row.div_name,
                });
            }
        });

        // Extract unique branches
        const branchesMap = new Map();
        rows.forEach(row => {
            if (row.brn_sno && row.brn_name && !branchesMap.has(row.brn_sno)) {
                branchesMap.set(row.brn_sno, {
                    value: row.brn_sno,
                    label: row.brn_name,
                });
            }
        });

        // Extract unique departments
        const departmentsMap = new Map();
        rows.forEach(row => {
            if (row.dept_sno && row.dept_name && !departmentsMap.has(row.dept_sno)) {
                departmentsMap.set(row.dept_sno, {
                    value: row.dept_sno,
                    label: row.dept_name,
                });
            }
        });

        return {
            companies: Array.from(companiesMap.values()),
            divisions: Array.from(divisionsMap.values()),
            branches: Array.from(branchesMap.values()),
            departments: Array.from(departmentsMap.values()),
        };
    }

    // Get distinct companies
    static async getCompanies(searchTerm = null) {
        try {
            const request = mssqlPool.request();
            request.input('searchTerm', mssql.NVarChar(100), searchTerm ? CommonMasterServices.extractValue(searchTerm) : null);

            const result = await request.execute('sp_nt_GetCompaniesList');
            
            return result.recordset.length > 0 ? result.recordset.map(row => ({
                value: row.com_sno,
                label: row.com_name,
            })) : [];
        } catch (error) {
            console.error('Database Error:', error);
            throw new Error(`Database error: ${error.message}`);
        }
    }

    // Get divisions by company
    static async getDivisionsByCompany(companyId, searchTerm = null) {
        try {
            const request = mssqlPool.request();
            request.input('com_sno', mssql.Int, CommonMasterServices.extractValue(companyId));
            request.input('searchTerm', mssql.NVarChar(100), searchTerm ? CommonMasterServices.extractValue(searchTerm) : null);

            const result = await request.execute('sp_nt_GetDivisionsByCompany');
            
            return result.recordset.length > 0 ? result.recordset.map(row => ({
                value: row.div_sno,
                label: row.div_name,
              
                companyId: CommonMasterServices.extractValue(companyId)
            })) : [];
        } catch (error) {
            console.error('Database Error:', error);
            throw new Error(`Database error: ${error.message}`);
        }
    }

    // Get branches by company and division
    static async getBranchesByCompanyDivision(companyId, divisionId, searchTerm = null) {
        try {
            const request = mssqlPool.request();
            request.input('com_sno', mssql.Int, CommonMasterServices.extractValue(companyId));
            request.input('div_sno', mssql.Int, CommonMasterServices.extractValue(divisionId));
            request.input('searchTerm', mssql.NVarChar(100), searchTerm ? CommonMasterServices.extractValue(searchTerm) : null);

            const result = await request.execute('sp_nt_GetBranchesByCompanyDivision');
            
            return result.recordset.length > 0 ? result.recordset.map(row => ({
                value: row.brn_sno,
                label: row.brn_name,
                companyId: CommonMasterServices.extractValue(companyId),
                divisionId: CommonMasterServices.extractValue(divisionId)
            })) : [];
        } catch (error) {
            console.error('Database Error:', error);
            throw new Error(`Database error: ${error.message}`);
        }
    }

    static async getDepartmentsByHierarchy(companyId, divisionId, branchId, searchTerm = null) {
        try {
            const request = mssqlPool.request();
            request.input('com_sno', mssql.Int, CommonMasterServices.extractValue(companyId));
            request.input('div_sno', mssql.Int, CommonMasterServices.extractValue(divisionId));
            request.input('brn_sno', mssql.Int, CommonMasterServices.extractValue(branchId));
            request.input('searchTerm', mssql.NVarChar(100), searchTerm ? CommonMasterServices.extractValue(searchTerm) : null);

            const result = await request.execute('sp_nt_GetDepartmentsByHierarchy');
            
            return result.recordset.length > 0 ? result.recordset.map(row => ({
                value: row.dept_sno,
                label: row.dept_name,
               
                companyId: CommonMasterServices.extractValue(companyId),
                divisionId: CommonMasterServices.extractValue(divisionId),
                branchId: CommonMasterServices.extractValue(branchId)
            })) : [];
        } catch (error) {
            console.error('Database Error:', error);
            throw new Error(`Database error: ${error.message}`);
        }
    }
        static async getSignUpEmployee(masterField = {}) {
        try {
            const request = mssqlPool.request();
            const result = await request.execute('sp_nt_GetSignUpEmployes');
            return result.recordset;
        } catch (error) {
            console.error('Database Error:', error);
            throw new Error(`Database error: ${error.message}`);
        }
    }
}

export default CommonMasterServices;
