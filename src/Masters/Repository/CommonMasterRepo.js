
import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";
import { searchProductOptions as filterProductOptions } from "../productSearch.js";
import { normalizeHsnSearchParams, hsnRowsToResult, buildHsnIndex, searchHsnIndex } from "../hsnSearch.js";
let mssqlPool = await initializeDatabase();

// The active product list in option shape, kept briefly in memory so a keyword search (one request per
// pause in typing) does not re-run the 4-table join every time. Dropped whenever a product is created,
// edited or deleted through the masters API; the TTL is only a backstop for changes made elsewhere.
const PRODUCT_OPTIONS_TTL_MS = 30_000;
let productOptionsCache = { at: 0, options: null, loading: null };
const invalidateProductOptionsCache = () => { productOptionsCache = { at: 0, options: null, loading: null }; };

// The active services in product-option shape, for the PR page's Product field (which lists services too). Same
// idea as the product cache above; dropped when a service is created / edited / deleted through the masters API.
const SERVICE_OPTIONS_TTL_MS = 30_000;
let serviceOptionsCache = { at: 0, options: null };
const invalidateServiceOptionsCache = () => { serviceOptionsCache = { at: 0, options: null }; };

// The HSN master (~21.7 thousand rows, rarely changed) kept in memory, so neither the picker's search nor the master
// list costs a database query per request. Dropped whenever an HSN is created, edited or deleted through the masters
// API; the TTL is only a backstop for changes made directly in the database.
const HSN_CACHE_TTL_MS = 5 * 60_000;
let hsnCache = { at: 0, data: null, loading: null };
const invalidateHsnCache = () => { hsnCache = { at: 0, data: null, loading: null }; };

class CommonMasterRepo {
    constructor() {
        this.storedProcedureMap = {
            'CompanyMaster': 'sp_nt_GetCompanyRecords',
            'DivisionMaster': 'sp_nt_GetDivisionsRecords', 
            'BranchMaster': 'sp_nt_GetBranchesRecords',
            'UomMaster': 'sp_nt_GetUomRecords',
            'UomClassMaster': 'sp_nt_GetUomClassRecords',
            'GSTStateCodeMaster': 'sp_nt_GetStateGstRecords',
            'AcYearMaster': 'sp_nt_GetAcYearRecords',
            'PriorityMaster': 'sp_nt_GetPriorityRecords',
            'DeptMaster': 'sp_nt_GetDeptRecords',
            'ScreenMaster': 'sp_nt_GetScreenRecords',
            'ScreenPermission': 'sp_nt_GetScreenPermissionRecords',
            'getCompanyDetailsByHierarchy': 'sp_nt_all_com_details_in_hierachy',
            'ProductMaster': 'sp_nt_GetProductRecords',
            'CategoryMaster': 'sp_nt_GetCategoryRecords',
            'SubCategoryMaster': 'sp_nt_GetSubCategoryRecords',
            'ProductCategoryMaster': "sp_product_catagory",
            'ProductSubCategoryMaster': "sp_product_sub_catagory",
            "WorkflowMaster": "sp_nt_GetWorkflowMaster",
            "SupplierCatagoryMaster": "usp_GetSupplierCategoryRecords",
            "BusinessDetailsMatster": "sp_Get_Business_Details",
            "TransportMaster": "sp_nt_GetTransportRecords",
            "BankAccountTypeMaster": "sp_nt_GetBankAccountTypeRecords",
            "PaymentTermsMaster": "sp_nt_GetPaymentTermsRecords",
            "WarehouseLocationMaster": "sp_nt_GetWarehouseLocationRecords",
            "DesignationMaster": "sp_nt_GetDesignationRecords",
            "VendorMaster": "sp_nt_GetApprovedVendorsForServicePicker",
            // Restricted to vendor_category SERVICE / BOTH (the supplier's KYC "Supplier Category" is
            // Service or Product & Service) — used by Service Agreement's supplier pickers.
            // VendorMaster stays unrestricted for the screens that pay every supplier (Payment, VendorBill).
            "ServiceKycVendorMaster": "sp_nt_GetApprovedServiceKycVendorsForPicker",
            // Restricted to vendor_category PRODUCT / BOTH (or no category yet) — the Purchase-side
            // pickers that name a supplier up front: Vendor-Driven PR, Special Agreement (sql/172).
            "ProductVendorMaster": "sp_nt_GetApprovedProductVendorsForPicker",
            "PaymentModeMaster": "sp_nt_GetPaymentModeRecords",
            "TdsSectionMaster": "sp_nt_GetTdsSectionRecords",
            "ServiceTypeMaster": "sp_nt_GetServiceTypeRecords",
            "ServiceMaster": "sp_nt_GetServiceRecords",
            "RecurrenceCadenceMaster": "sp_nt_GetRecurrenceCadenceRecords",
            // Chart of accounts (from the Tally trial balance). AccountLedgerMaster = postable Asset/Expense
            // ledgers only, for the Product form's Account Head picker (sql/131).
            "AccountHeadMaster": "sp_nt_GetAccountHeadRecords",
            // Stock types offered on a Product Sub Category (sql/136). Active entries only.
            "StockTypeMaster": "sp_nt_GetStockTypeRecords",
            // Sender bank accounts + payment file type of a Payment Run (sql/138). Org scoped by company.
            "PaymentBankMaster": "sp_nt_GetPaymentBankRecords",
            // Layout of the payment file, bank by bank (sql/149): the format and its columns.
            "BankFileFormatMaster": "sp_nt_GetBankFileFormatRecords",
            "BankFileFormatColumnMaster": "sp_nt_GetBankFileFormatColumnRecords",
            "AccountLedgerMaster": "sp_nt_GetAccountLedgerOptions",
            // Goods HSN codes + GST rate (sql/168). The Product form does not load this list: it searches it (searchHsnOptions).
            "HsnMaster": "sp_nt_GetHsnRecords",
            // The company's own vehicles (sql/200).
            "VehicleMaster": "sp_nt_GetVehicleRecords"
        };

        this.createProcedureMap = {
            'CompanyMaster': 'sp_nt_CreateCompanyRecords',
            'DivisionMaster': 'sp_nt_CreateDivRecords',
            'BranchMaster': 'sp_nt_CreateBranchRecords',
            'UomMaster': 'sp_nt_CreateUomRecords',
            'UomClassMaster': 'sp_nt_CreateUomClassRecords',
            'GSTStateCodeMaster': 'sp_nt_CreateGstStateRecords',
            'AcYearMaster': 'sp_nt_CreateAcYearRecords',
            'PriorityMaster': 'sp_nt_CreatePriorityRecords',
            'DeptMaster': 'sp_nt_CreateDeptRecords',
             'HierarchyMaster': 'sp_GetHierarchicalData',
            'ScreenMaster': 'sp_nt_CreateScreenRecords',
            'ScreenPermission': 'sp_nt_CreatePermissionRecords',
            'ProductMaster': 'sp_nt_CreateProductRecord',
            'ProductCategoryMaster': 'sp_nt_CreateCategoryRecords',
            'ProductSubCategoryMaster': 'sp_nt_CreateSubCategoryRecords',
            "WorkflowMaster": "sp_nt_CreateWorkflowMaster",
            "TransportMaster": "sp_nt_CreateTransportRecords",
            "BankAccountTypeMaster": "sp_nt_CreateBankAccountTypeRecords",
            "PaymentTermsMaster": "sp_nt_CreatePaymentTermsRecords",
            "WarehouseLocationMaster": "sp_nt_CreateWarehouseLocationRecords",
            "DesignationMaster": "sp_nt_CreateDesignationRecords",
            "SupplierCatagoryMaster": "sp_nt_CreateSupplierCategoryRecords",
            "PaymentModeMaster": "sp_nt_CreatePaymentModeRecords",
            "TdsSectionMaster": "sp_nt_CreateTdsSectionRecords",
            "ServiceTypeMaster": "sp_nt_CreateServiceTypeRecords",
            "ServiceMaster": "sp_nt_CreateServiceRecords",
            "RecurrenceCadenceMaster": "sp_nt_CreateRecurrenceCadenceRecords",
            "AccountHeadMaster": "sp_nt_CreateAccountHeadRecords",
            "StockTypeMaster": "sp_nt_CreateStockTypeRecords",
            "PaymentBankMaster": "sp_nt_CreatePaymentBankRecords",
            "BankFileFormatMaster": "sp_nt_CreateBankFileFormatRecords",
            "BankFileFormatColumnMaster": "sp_nt_CreateBankFileFormatColumnRecords",
            "HsnMaster": "sp_nt_CreateHsnRecords",
            "VehicleMaster": "sp_nt_CreateVehicleRecords"
        };

        // lowercase keys: updateCommonMaster/deleteCommonMaster look up with
        // masterField.toLowerCase() — see backend-stpl/sql/100_masters_full_crud.sql
        // for the procedures themselves (one new pair per master; Transport's
        // pair already existed and is unchanged).
        this.updateProcedureMap = {
            'companymaster': 'sp_nt_UpdateCompanyRecords',
            'divisionmaster': 'sp_nt_UpdateDivRecords',
            'branchmaster': 'sp_nt_UpdateBranchRecords',
            'deptmaster': 'sp_nt_UpdateDeptRecords',
            'uommaster': 'sp_nt_UpdateUomRecords',
            'uomclassmaster': 'sp_nt_UpdateUomClassRecords',
            'gststatecodemaster': 'sp_nt_UpdateGstStateRecords',
            'prioritymaster': 'sp_nt_UpdatePriorityRecords',
            'screenmaster': 'sp_nt_UpdateScreenRecords',
            'screenpermission': 'sp_nt_UpdatePermissionRecords',
            'workflowmaster': 'sp_nt_UpdateWorkflowMaster',
            'productcategorymaster': 'sp_nt_UpdateCategoryRecords',
            'productsubcategorymaster': 'sp_nt_UpdateSubCategoryRecords',
            'productmaster': 'sp_nt_UpdateProductRecord',
            'transportmaster': 'sp_nt_UpdateTransportRecords',
            'bankaccounttypemaster': 'sp_nt_UpdateBankAccountTypeRecords',
            'paymenttermsmaster': 'sp_nt_UpdatePaymentTermsRecords',
            'warehouselocationmaster': 'sp_nt_UpdateWarehouseLocationRecords',
            'designationmaster': 'sp_nt_UpdateDesignationRecords',
            'suppliercatagorymaster': 'sp_nt_UpdateSupplierCategoryRecords',
            'paymentmodemaster': 'sp_nt_UpdatePaymentModeRecords',
            'tdssectionmaster': 'sp_nt_UpdateTdsSectionRecords',
            'servicetypemaster': 'sp_nt_UpdateServiceTypeRecords',
            'servicemaster': 'sp_nt_UpdateServiceRecords',
            'recurrencecadencemaster': 'sp_nt_UpdateRecurrenceCadenceRecords',
            'accountheadmaster': 'sp_nt_UpdateAccountHeadRecords',
            'stocktypemaster': 'sp_nt_UpdateStockTypeRecords',
            'paymentbankmaster': 'sp_nt_UpdatePaymentBankRecords',
            'bankfileformatmaster': 'sp_nt_UpdateBankFileFormatRecords',
            'bankfileformatcolumnmaster': 'sp_nt_UpdateBankFileFormatColumnRecords',
            'hsnmaster': 'sp_nt_UpdateHsnRecords',
            'vehiclemaster': 'sp_nt_UpdateVehicleRecords',
        };

        this.deleteProcedureMap = {
            'companymaster': 'sp_nt_DeleteCompanyRecords',
            'divisionmaster': 'sp_nt_DeleteDivRecords',
            'branchmaster': 'sp_nt_DeleteBranchRecords',
            'deptmaster': 'sp_nt_DeleteDeptRecords',
            'uommaster': 'sp_nt_DeleteUomRecords',
            'uomclassmaster': 'sp_nt_DeleteUomClassRecords',
            'gststatecodemaster': 'sp_nt_DeleteGstStateRecords',
            'prioritymaster': 'sp_nt_DeletePriorityRecords',
            'screenmaster': 'sp_nt_DeleteScreenRecords',
            'screenpermission': 'sp_nt_DeletePermissionRecords',
            'workflowmaster': 'sp_nt_DeleteWorkflowMaster',
            'productcategorymaster': 'sp_nt_DeleteCategoryRecords',
            'productsubcategorymaster': 'sp_nt_DeleteSubCategoryRecords',
            'productmaster': 'sp_nt_DeleteProductRecord',
            'transportmaster': 'sp_nt_DeleteTransportRecords',
            'bankaccounttypemaster': 'sp_nt_DeleteBankAccountTypeRecords',
            'paymenttermsmaster': 'sp_nt_DeletePaymentTermsRecords',
            'warehouselocationmaster': 'sp_nt_DeleteWarehouseLocationRecords',
            'designationmaster': 'sp_nt_DeleteDesignationRecords',
            'suppliercatagorymaster': 'sp_nt_DeleteSupplierCategoryRecords',
            'paymentmodemaster': 'sp_nt_DeletePaymentModeRecords',
            'tdssectionmaster': 'sp_nt_DeleteTdsSectionRecords',
            'servicetypemaster': 'sp_nt_DeleteServiceTypeRecords',
            'servicemaster': 'sp_nt_DeleteServiceRecords',
            'recurrencecadencemaster': 'sp_nt_DeleteRecurrenceCadenceRecords',
            'accountheadmaster': 'sp_nt_DeleteAccountHeadRecords',
            'stocktypemaster': 'sp_nt_DeleteStockTypeRecords',
            'paymentbankmaster': 'sp_nt_DeletePaymentBankRecords',
            'bankfileformatmaster': 'sp_nt_DeleteBankFileFormatRecords',
            'bankfileformatcolumnmaster': 'sp_nt_DeleteBankFileFormatColumnRecords',
            'hsnmaster': 'sp_nt_DeleteHsnRecords',
            'vehiclemaster': 'sp_nt_DeleteVehicleRecords',
        };
        this.fieldMappings = {
        'CompanyMaster': { label: 'com_name', value: 'com_sno' },
        // div_prefix: the PO creation step names the billing org "<Division> - <Branch>" and drops a branch
        // name's leading division code ("SKTM-Coimbatore" -> "Coimbatore"), same as the PO PDF.
        'DivisionMaster': { label: 'div_name', value: 'div_sno', extra: ['com_sno', 'div_prefix'] },
        'BranchMaster': { label: 'brn_name', value: 'brn_sno', extra: ['div_sno', 'com_sno'] },
        // extra: needed so the Product form can tell, per selected UOM, whether
        // it's a non-base unit with no fixed conversion (e.g. Box, Tin) — that's
        // when prod_uom_con_factor must be captured on the product itself.
        // uom_class (MASS/VOLUME/LENGTH/AREA/QUANTITY) lets it further offer only
        // same-class units when picking what that factor is denominated in.
        'UomMaster': { label: 'uom_name', value: 'uom_sno', extra: ['uom_base_uom_flag', 'uom_con_factor', 'uom_class'] },
        // value = uom_class_code (not the sno) — uom_master.uom_class stores the code string.
        'UomClassMaster': { label: 'uom_class_name', value: 'uom_class_code', extra: ['uom_class_sno'] },
        'GSTStateCodeMaster': { label: 'gst_code', value: 'gst_sno' },
        'AcYearMaster': { label: 'ac_year', value: 'ac_sno' },
        'PriorityMaster': { label: 'priority_name', value: 'priority_sno' },
        'DeptMaster': { label: 'dept_name', value: 'dept_sno', extra: ['brn_sno', 'div_sno', 'com_sno'] },
        'ScreenMaster': { label: 'screen_name', value: 'screen_id' },
        'ProductMaster': { label: 'prod_name', value: 'prod_sno', extra: ['prod_code', 'uom_sno', 'uom_name', 'prod_uom_con_uom_sno'] },
        'CategoryMaster': { label: 'cat_name', value: 'cat_sno' },
        'SubCategoryMaster': { label: 'subcat_name', value: 'subcat_sno' },
        // Lets the Product form (and anywhere else ProductSubCategoryMaster
        // options are consumed) see each subcategory's Regular/Non-Regular
        // flag without a second lookup — was previously undefined here and
        // fell through to the generic name/id heuristic below.
        'ProductSubCategoryMaster': { label: 'subcat_name', value: 'subcat_sno', extra: ['subcat_stock_type'] },
        'SupplierCatagoryMaster': { label: 'supp_cat_name', value: 'supp_cat_code' },
        'PaymentModeMaster': { label: 'payment_mode_name', value: 'payment_mode_code' },
        'TransportMaster': { label: 'transport_name', value: 'transport_sno' },
        // value = account_type_name (not the sno) — KYC's ac_type column stores free text,
        // no ac_type_sno FK exists, so the option value must be the text itself.
        'BankAccountTypeMaster': { label: 'account_type_name', value: 'bank_account_type_sno', extra: ['bank_account_type_sno', 'account_type_code'] },
        // value = payment_terms_name (not the sno) — supplier_quotation_info.payment_terms stores the text.
        'PaymentTermsMaster': { label: 'payment_terms_name', value: 'payment_terms_name', extra: ['payment_terms_sno', 'payment_terms_code'] },
        'WarehouseLocationMaster': { label: 'location_name', value: 'location_sno', extra: ['location_code', 'com_snos', 'div_snos', 'brn_snos'] },
        'DesignationMaster': { label: 'designation_name', value: 'designation_sno', extra: ['designation_code'] },
        'VendorMaster': { label: 'company_name', value: 'kyc_basic_info_sno', extra: ['supp_code', 'email', 'mobile_number'] },
        'ServiceKycVendorMaster': { label: 'company_name', value: 'kyc_basic_info_sno', extra: ['supp_code', 'email', 'mobile_number'] },
        'ProductVendorMaster': { label: 'company_name', value: 'kyc_basic_info_sno', extra: ['supp_code', 'email', 'mobile_number'] },
        'ServiceTypeMaster': { label: 'service_type_name', value: 'service_type_sno', extra: ['service_type_code'] },
        'ServiceMaster': { label: 'service_name', value: 'service_sno', extra: ['service_type_sno', 'service_type_code', 'default_uom_sno'] },
        'RecurrenceCadenceMaster': { label: 'cadence_name', value: 'recurrence_cadence_sno', extra: ['cadence_code', 'interval_unit', 'interval_value'] },
        // Parent picker on the Account Head master lists the whole chart; the Product form uses AccountLedgerMaster (ledgers only).
        'AccountHeadMaster': { label: 'head_path', value: 'head_sno', extra: ['head_code', 'head_type', 'is_group'] },
        'AccountLedgerMaster': { label: 'head_label', value: 'head_sno', extra: ['head_code', 'head_type'] },
        // value = stock_type_name (not the sno) — subcategory_master.subcat_stock_type stores the name,
        // and the GRN/inventory/asset procs compare that string directly (sql/136).
        'StockTypeMaster': { label: 'stock_type_name', value: 'stock_type_name', extra: ['stock_type_desc', 'is_system'] },
        'PaymentBankMaster': { label: 'profile_name', value: 'payment_bank_sno', extra: ['com_sno', 'div_sno', 'brn_sno', 'bank_name', 'file_code', 'is_default'] },
        // value = format_sno: the Payment Bank master stores the number (sql/149).
        'BankFileFormatMaster': { label: 'format_name', value: 'format_sno', extra: ['delimiter', 'has_header', 'line_ending', 'quote_text'] },
        'VehicleMaster': { label: 'registration_number', value: 'vehicle_sno', extra: ['vehicle_type', 'fuel_type', 'model_name', 'brn_sno'] },
    };

    }

    // Only these masterFields carry a company/division/branch identity on
    // their own rows — every other masterField (UomMaster, CategoryMaster,
    // ProductMaster, WorkflowMaster, ...) is global reference data with no
    // org concept, so it keeps calling its SP with zero parameters exactly
    // as before. See backend-stpl/sql/79_masters_hierarchy_scope.sql.
    static ORG_SCOPED_MASTER_FIELDS = new Set([
        'CompanyMaster', 'DivisionMaster', 'BranchMaster', 'DeptMaster', 'WarehouseLocationMaster',
        // a company's bank accounts are only listed to users who may see that company (sql/138)
        'PaymentBankMaster',
        // an approved supplier registered for one company is offered only to users who may see that company (sql/164)
        'VendorMaster',
        // same scope for the Purchase-side supplier picker (sql/172)
        'ProductVendorMaster',
    ]);

    async getAllCommonMasters(masterField, hierarchyJson) {
        try {
            const field = masterField.trim();
            const storedProcedure = this.storedProcedureMap[field];

            if (!storedProcedure) {
                throw new Error(`Invalid master field: ${masterField}`);
            }

            const parameters = CommonMasterRepo.ORG_SCOPED_MASTER_FIELDS.has(field)
                ? { hierarchy: hierarchyJson ?? [] }
                : undefined;
            if (field === 'HsnMaster') return (await this.#getHsnData()).rows;
            const result = await this.executeStoredProcedure(storedProcedure, parameters);
            return result;
        } catch (error) {
            throw new Error(`Error fetching ${masterField} data: ${error.message}`);
        }
    }

    async getCommonMasterById(id, masterField) {
        try {
            const storedProcedure = this.storedProcedureMap[masterField.toLowerCase()];
            
            if (!storedProcedure) {
                throw new Error(`Invalid master field: ${masterField}`);
            }

            // Modify SP name for getting by ID or use parameters
            const result = await this.executeStoredProcedure(storedProcedure, { id });
            return result;
        } catch (error) {
            throw new Error(`Error fetching ${masterField} by ID: ${error.message}`);
        }
    }

    async createCommonMaster(masterField, data) {
        try {
            const storedProcedure = this.createProcedureMap[masterField];
            
            if (!storedProcedure) {
                throw new Error(`Invalid master field: ${masterField}`);
            }

            const result = await this.executeStoredProcedure(storedProcedure, data);
            if (String(masterField).toLowerCase() === 'productmaster') invalidateProductOptionsCache();
            if (String(masterField).toLowerCase() === 'servicemaster') invalidateServiceOptionsCache();
            if (String(masterField).toLowerCase() === 'hsnmaster') invalidateHsnCache();
            console.log(result)
            return result;
        } catch (error) {
            console.error(`Error creating ${masterField}:`, error);
            throw new Error(`Error creating ${masterField}: ${error.message}`);
        }
    }

    async updateCommonMaster(id, masterField, data) {
        try {
            const storedProcedure = this.updateProcedureMap[masterField.toLowerCase()];
            
            if (!storedProcedure) {
                throw new Error(`Invalid master field: ${masterField}`);
            }

            const result = await this.executeStoredProcedure(storedProcedure, { id, ...data });
            if (String(masterField).toLowerCase() === 'productmaster') invalidateProductOptionsCache();
            if (String(masterField).toLowerCase() === 'servicemaster') invalidateServiceOptionsCache();
            if (String(masterField).toLowerCase() === 'hsnmaster') invalidateHsnCache();
            return result;
        } catch (error) {
            throw new Error(`Error updating ${masterField}: ${error.message}`);
        }
    }

    async deleteCommonMaster(id, masterField) {
        try {
            const storedProcedure = this.deleteProcedureMap[masterField.toLowerCase()];

            if (!storedProcedure) {
                throw new Error(`Invalid master field: ${masterField}`);
            }

            const result = await this.executeStoredProcedure(storedProcedure, { id });
            if (masterField.toLowerCase() === 'productmaster') invalidateProductOptionsCache();
            if (masterField.toLowerCase() === 'servicemaster') invalidateServiceOptionsCache();
            if (masterField.toLowerCase() === 'hsnmaster') invalidateHsnCache();
            return result;
        } catch (error) {
            throw new Error(`Error deleting ${masterField}: ${error.message}`);
        }
    }

    // Every active company, ignoring the caller's org scope (sp_nt_GetCompanyRecords with no parameter is
    // unfiltered). Only used to catch duplicates: a company outside the caller's scope still owns its
    // GSTIN, name and prefix.
    async getAllCompaniesUnscoped() {
        return this.executeStoredProcedure(this.storedProcedureMap['CompanyMaster']);
    }

    // Every value already stored in one code / prefix column - active and inactive rows alike, whatever the
    // caller's org scope - so a generated code can never repeat an old one. `table` and `column` always come
    // from AUTO_CODE_MASTERS (validation/autoCodes.js), never from a request.
    async getExistingCodes(table, column) {
        try {
            const result = await mssqlPool.request().query(`SELECT [${column}] AS code FROM dbo.[${table}]`);
            return result.recordset.map((r) => r.code);
        } catch (error) {
            throw new Error(`Database error: ${error.message}`);
        }
    }

    async executeStoredProcedure(procedureName, parameters) {
        try {
            const request = mssqlPool.request();
            if (parameters !== undefined) {
                request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify(parameters));
            }
            const result = await request.execute(procedureName);
            return result.recordset;
        } catch (error) {
            throw new Error(`Database error: ${error.message}`);
        }
    }
    async getAllCompanyByHierarchy() {
        try {
            const storedProcedure = this.storedProcedureMap['getCompanyDetailsByHierarchy']; 
            if (!storedProcedure) {
                throw new Error(`Invalid stored procedure `);
            }
            const result = await this.executeStoredProcedure(storedProcedure);
            return result;
        } catch (error) {
            throw new Error(`Error fetching hierarchical data: ${error.message}`);
        }
    }
// Active products in the same option shape getRequiredMasterForOptions returns for 'ProductMaster'
// (label, value, prod_code, uom_sno, uom_name, prod_uom_con_uom_sno), cached for PRODUCT_OPTIONS_TTL_MS.
async #getProductOptions() {
    const c = productOptionsCache;
    if (c.options && Date.now() - c.at < PRODUCT_OPTIONS_TTL_MS) return c.options;
    if (c.loading) return c.loading;
    const loading = (async () => {
        const rows = await this.executeStoredProcedure(this.storedProcedureMap['ProductMaster']);
        return this.#transformToOptions(rows, 'ProductMaster');
    })();
    c.loading = loading;
    try {
        const options = await loading;
        // Only store the result if no product was created/edited/deleted while we were reading.
        if (productOptionsCache === c) productOptionsCache = { at: Date.now(), options, loading: null };
        return options;
    } finally {
        if (productOptionsCache === c) c.loading = null;
    }
}

// Active services as picker options: value 'S<service_sno>' (can never clash with a numeric product id), label = the
// service name, default unit as the unit hint. Statutory services (PF, ESI, ...) are paid through the Statutory
// Payments screen, not requisitioned, so they are left out. A failure here must never break the product list.
async #getServiceOptions() {
    const c = serviceOptionsCache;
    if (c.options && Date.now() - c.at < SERVICE_OPTIONS_TTL_MS) return c.options;
    try {
        const rows = await this.executeStoredProcedure(this.storedProcedureMap['ServiceMaster']);
        const options = (Array.isArray(rows) ? rows : [])
            .filter((r) => String(r.service_type_code ?? '').toUpperCase() !== 'STATUTORY')
            .map((r) => ({
                label: String(r.service_name ?? ''),
                value: `S${r.service_sno}`,
                prod_code: r.service_code ?? null,
                uom_sno: r.default_uom_sno ?? null,
                uom_name: r.default_uom_name ?? null,
                prod_uom_con_uom_sno: null,
                item_type: 'service',
                service_sno: r.service_sno,
            }));
        if (serviceOptionsCache === c) serviceOptionsCache = { at: Date.now(), options };
        return options;
    } catch (error) {
        console.warn('Could not load services for the product search:', error.message);
        return [];
    }
}

// Keyword search for the product pickers: returns { items, total } with at most `limit` options.
// See ../productSearch.js for the matching rules. includeServices (the PR page only) adds the active services.
async searchProductOptions({ q, limit, ids, includeServices } = {}) {
    try {
        const products = await this.#getProductOptions();
        const services = includeServices === true ? await this.#getServiceOptions() : [];
        return filterProductOptions(products, { q, limit, ids, services });
    } catch (error) {
        throw new Error(`Error searching products: ${error.message}`);
    }
}

// { rows, index } of the active HSN master, cached for HSN_CACHE_TTL_MS. Concurrent callers share one load.
async #getHsnData() {
    const c = hsnCache;
    if (c.data && Date.now() - c.at < HSN_CACHE_TTL_MS) return c.data;
    if (c.loading) return c.loading;
    const loading = (async () => {
        const rows = await this.executeStoredProcedure(this.storedProcedureMap['HsnMaster']);
        return { rows, index: buildHsnIndex(rows) };
    })();
    c.loading = loading;
    try {
        const data = await loading;
        // Only store the result if no HSN was created/edited/deleted while we were reading.
        if (hsnCache === c) hsnCache = { at: Date.now(), data, loading: null };
        return data;
    } finally {
        if (hsnCache === c) c.loading = null;
    }
}

// Keyword search for the Product form's HSN picker: returns { items, total } with at most `limit` options
// ({ label, value: hsn_code, hsn_code, hsn_description, gst_rate, rate_basis }). The matching is done here on the
// cached master (see ../hsnSearch.js) - the table has ~21.7 thousand rows, far too many to ship to the browser.
async searchHsnOptions({ q, limit } = {}) {
    try {
        const { index } = await this.#getHsnData();
        const rows = searchHsnIndex(index, normalizeHsnSearchParams({ q, limit }));
        return hsnRowsToResult(rows);
    } catch (error) {
        throw new Error(`Error searching HSN codes: ${error.message}`);
    }
}

async getRequiredMasterForOptions(masterFields, hierarchyJson) {
    try {
        if (!Array.isArray(masterFields) || masterFields.length === 0) {
            throw new Error('masterFields must be a non-empty array');
        }

        const results = {};

        // Fetch all masters in parallel
        const promises = masterFields.map(async (masterField) => {
            try {
                const field = masterField.trim();
                const storedProcedure = this.storedProcedureMap[field];

                if (!storedProcedure) {
                    console.warn(`Invalid master field: ${masterField}`);
                    return { masterField, data: [] };
                }

                // Same org-scoping as the generic GET /:masterField dispatch
                // (getAllCommonMasters) — a Company/Division/Branch/Dept/
                // WarehouseLocation dropdown must not offer options outside
                // the caller's own allowed hierarchy.
                const parameters = CommonMasterRepo.ORG_SCOPED_MASTER_FIELDS.has(field)
                    ? { hierarchy: hierarchyJson ?? [] }
                    : undefined;
                const data = await this.executeStoredProcedure(storedProcedure, parameters);
                return { masterField, data };
            } catch (error) {
                console.error(`Error fetching ${masterField}:`, error.message);
                return { masterField, data: [] };
            }
        });

        const fetchedData = await Promise.all(promises);

        // Transform each master data into {label, value} format
        fetchedData.forEach(({ masterField, data }) => {
            results[masterField] = this.#transformToOptions(data, masterField);
        });

        return results;
    } catch (error) {
        throw new Error(`Error in getRequiredMasterForOptions: ${error.message}`);
    }
}
   #transformToOptions(data, masterField) {
    if (!Array.isArray(data) || data.length === 0) {
        return [];
    }

    // Define label and value field mappings for each master
 
    const mapping = this.fieldMappings[masterField];
    
    if (!mapping) {
        // Fallback: try to detect common field patterns
        const firstItem = data[0];
        const keys = Object.keys(firstItem);
        
        const labelField = keys.find(k => 
            k.toLowerCase().includes('name') || 
            k.toLowerCase().includes('description')
        ) || keys[1] || keys[0];
        
        const valueField = keys.find(k => 
            k.toLowerCase().includes('id') || 
            k.toLowerCase().includes('code')
        ) || keys[0];

        return data.map(item => ({
            label: item[labelField]?.toString() || '',
            value: item[valueField]
        }));
    }

    return data.map(item => {
        const option = {
            label: item[mapping.label]?.toString() || '',
            value: item[mapping.value]
        };
        if (mapping.extra) {
            mapping.extra.forEach(field => {
                // node-mssql merges same-named columns from joined tables
                // (e.g. product_master.uom_sno + uom_master.uom_sno) into an array.
                const v = Array.isArray(item[field]) ? item[field][0] : item[field];
                option[field] = v ?? null;
            });
        }
        return option;
    });
}

}

export default CommonMasterRepo;
