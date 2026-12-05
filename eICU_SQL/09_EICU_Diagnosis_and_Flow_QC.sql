-- ============================================================================
-- 09_EICU_Diagnosis_and_Flow_QC.sql
--
-- Study:
-- Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis:
-- a paired landmark analysis with external validation
--
-- Database: eICU Collaborative Research Database (eICU-CRD) v2.0
-- SQL dialect: PostgreSQL
--
-- Purpose
-- -------
-- This module reproduces the eICU-CRD diagnosis-composition and cohort-flow
-- quality-control analyses used during revision. It supports:
--   * Figure 1 cohort-flow verification;
--   * Supplementary Table S8 diagnosis composition;
--   * Supplementary Table S12 diagnosis-defined subgroup analyses; and
--   * checks of diagnosis timing and diagnosis-priority fields.
--
-- This file DOES NOT redefine the primary prediction cohort. The main cohort is
-- constructed with the same direct-ICD COPD eligibility, paired blood-gas and
-- common 24-h landmark rules used in the primary eICU extraction.
--
-- COPD eligibility codes
-- ----------------------
--   COPD:   ICD-9-CM 491.20 or ICD-10-CM J44.9
--   AECOPD: ICD-9-CM 491.21 or ICD-10-CM J44.1
--
-- Additional diagnosis groups used for DESCRIPTION / exploratory subgroups
-- -------------------------------------------------------------------------
--   Explicit AECOPD:               491.21 or J44.1
--   Acute COPD + infection:        491.22 or J44.0
--   Acute respiratory failure:     518.81, 518.84,
--                                  J96.0[0-2], J96.2[0-2]
--   Acute-on-chronic respiratory
--   failure:                       518.84, J96.2[0-2]
--
-- Important interpretation notes
-- ------------------------------
-- 1. diagnosis rows are ICU-stay documentation and may be entered after the
--    24-h landmark. Any-position, by-24-h, primary-priority and primary-by-24-h
--    indicators are therefore retained separately.
-- 2. diagnosispriority='primary' is an eICU priority label and is not directly
--    equivalent to a first-listed hospital discharge diagnosis in MIMIC-IV.
-- 3. Absence of a target diagnosis code means only that the code was not found
--    in the evaluated source/scope; it does not prove clinical absence.
-- 4. admissiondx and patient.apacheadmissiondx text flags are conservative
--    descriptive candidates only and are not used to define the main cohort or
--    the formal ICD-based subgroup analyses.
-- 5. eICU blood-gas sample origin cannot be independently verified; the same
--    historical laboratory mapping used in the main extraction is retained.
--
-- Landmark-flow reporting
-- -----------------------
-- Raw landmark failure reasons can overlap. For Figure 1, mutually exclusive
-- categories are assigned in this order:
--     documented death by 24 h
--     -> hospital departure by 24 h
--     -> ICU departure by 24 h
--     -> missing ICU discharge offset
--     -> other failure
-- This ordering changes reporting categories only; it does not alter cohort
-- membership.
--
-- Expected QC targets from the locked analysis
-- --------------------------------------------
--   Adult COPD-related ICU stays:                  13,833
--   Non-index stays excluded:                       3,965
--   Index ICU stays:                                9,868
--   Complete early paired blood gas:                5,695
--   No complete early paired blood gas:             4,173
--   Hypercapnic-acidosis cohort:                     2,504
--   Excluded before common 24-h landmark:              392
--     Death, mutually exclusive:                        46
--     Hospital departure, mutually exclusive:           36
--     ICU departure, mutually exclusive:               310
--   Final common 24-h landmark cohort:                2,112
--   28-day post-landmark in-hospital deaths:            249
--   Missing hospital discharge status in final cohort:   22
--
-- Diagnosis subgroup QC targets
-- -----------------------------
--   Explicit AECOPD or ARF, any diagnosis position: 1,628
--   Deaths in that subgroup:                         206
--   Explicit AECOPD or ARF, primary-priority ICD:    920
--   Deaths in that subgroup:                          89
--   Missing primary-priority ICD subgroup flag:      490
--
-- Output
-- ------
-- One row per final 24-h landmark ICU stay (expected N = 2,112).
-- The current R data-preparation interface expects 170 columns.
-- flow_* fields are cohort-level constants repeated on every patient row and
-- must not be summed across rows.
--
-- Recommended export name: EICU-C.xlsx or EICU-C.csv
--
-- Privacy
-- -------
-- Do not publish exported patient-level result files. Only SQL/R code and
-- aggregate, non-identifying outputs should be committed to the public repo.
--
-- Reproducibility note
-- --------------------
-- This public-release file preserves the executable SQL from the locked
-- revision analysis. Static equivalence does not substitute for execution in
-- an authorized local eICU-CRD environment.
-- ============================================================================

DROP TABLE IF EXISTS pg_temp.tmp_eicuc_result;
DROP TABLE IF EXISTS pg_temp.tmp_eicuc_flow;
DROP TABLE IF EXISTS pg_temp.tmp_eicuc_l24_reasons;
DROP TABLE IF EXISTS pg_temp.tmp_eicuc_early_bg_audit;
DROP TABLE IF EXISTS pg_temp.tmp_eicuc_admissiondx;
DROP TABLE IF EXISTS pg_temp.tmp_eicuc_dx;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_cohort;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_eligibility_bg;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_abg_events;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_basic;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_copd_stays;

-- =========================================================
-- STEP 1. Identify COPD-related ICU stays using direct ICD codes
--
-- Cross-check definition transplanted from the prior public-release eICU code:
--   COPD:   ICD-9-CM 491.20 or ICD-10-CM J44.9
--   AECOPD: ICD-9-CM 491.21 or ICD-10-CM J44.1
--
-- IMPORTANT:
--   * Only the diagnosis-code predicate is changed in this cross-check.
--   * Matching remains at patientunitstayid level, exactly as in the current
--     study's original EICU-A logic, so later index-stay/ABG/landmark rules
--     are not altered.
--   * No local dictionary schema is queried.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_copd_stays
ON COMMIT PRESERVE ROWS AS

SELECT DISTINCT
    dia.patientunitstayid

FROM eicu_crd.diagnosis AS dia

WHERE COALESCE(dia.icd9code, '')
      ~* E'(^|[^0-9A-Z])(491\\.20|J44\\.9|491\\.21|J44\\.1)([^0-9A-Z]|$)';

CREATE UNIQUE INDEX tmp_eicu_l24_copd_stays_idx
    ON tmp_eicu_l24_copd_stays (patientunitstayid);

ANALYZE tmp_eicu_l24_copd_stays;


-- =========================================================
-- STEP 2. Select the first ICU stay for each unique patient
-- before applying ABG eligibility
--
-- This preserves the established eICU cohort convention:
--   age 18-120;
--   unitvisitnumber = 1;
--   one ICU stay per uniquepid.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_basic
ON COMMIT PRESERVE ROWS AS

SELECT DISTINCT ON (pat.uniquepid)

    pat.uniquepid,
    pat.patienthealthsystemstayid,
    pat.patientunitstayid,

    CASE
        WHEN pat.age ~ '^[0-9]+$'
            THEN pat.age::integer
        ELSE 90
    END AS age,

    pat.gender,

    CASE
        WHEN LOWER(TRIM(COALESCE(pat.gender, ''))) = 'female'
            THEN 1
        WHEN LOWER(TRIM(COALESCE(pat.gender, ''))) = 'male'
            THEN 0
        ELSE NULL
    END AS female,

    pat.unitvisitnumber,
    pat.unitdischargeoffset,
    pat.hospitaldischargeoffset,
    pat.unitdischargestatus,
    pat.hospitaldischargestatus

FROM eicu_crd.patient AS pat

INNER JOIN tmp_eicu_l24_copd_stays AS copd
    ON copd.patientunitstayid = pat.patientunitstayid

WHERE
    (
        CASE
            WHEN pat.age ~ '^[0-9]+$'
                THEN pat.age::integer
            ELSE 90
        END
    ) BETWEEN 18 AND 120
  AND pat.unitvisitnumber = 1

ORDER BY
    pat.uniquepid,
    pat.unitvisitnumber,
    pat.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicu_l24_basic_unitstay_idx
    ON tmp_eicu_l24_basic (patientunitstayid);

CREATE INDEX tmp_eicu_l24_basic_healthstay_idx
    ON tmp_eicu_l24_basic (patienthealthsystemstayid);

CREATE INDEX tmp_eicu_l24_basic_uniquepid_idx
    ON tmp_eicu_l24_basic (uniquepid);

ANALYZE tmp_eicu_l24_basic;


-- =========================================================
-- STEP 3. Extract complete paired ABGs needed for eligibility
-- and both information cutoffs
--
-- Broad extraction window:
--   ICU -12 h through ICU +24 h
--   offset -720 through +1440 minutes.
--
-- pH labnameid:    100090
-- PaCO2 labnameid: 100086
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_abg_events
ON COMMIT PRESERVE ROWS AS

WITH abg_raw AS (

    SELECT
        b.uniquepid,
        b.patienthealthsystemstayid,
        b.patientunitstayid,

        lab.labresultoffset::integer AS offset_min,

        MAX(
            CASE
                WHEN lab.labnameid = 100090
                    THEN lab.labresult
            END
        ) AS ph_raw,

        MAX(
            CASE
                WHEN lab.labnameid = 100086
                    THEN lab.labresult
            END
        ) AS paco2_raw

    FROM tmp_eicu_l24_basic AS b

    INNER JOIN eicu_crd.lab AS lab
        ON lab.patientunitstayid = b.patientunitstayid
       AND lab.labresultoffset BETWEEN -720 AND 1440
       AND lab.labnameid IN (100090, 100086)

    WHERE lab.labresult IS NOT NULL

    GROUP BY
        b.uniquepid,
        b.patienthealthsystemstayid,
        b.patientunitstayid,
        lab.labresultoffset
)

SELECT
    uniquepid,
    patienthealthsystemstayid,
    patientunitstayid,
    offset_min,

    CASE
        WHEN ph_raw BETWEEN 6.8 AND 7.8
            THEN ph_raw
        ELSE NULL
    END AS ph,

    CASE
        WHEN paco2_raw BETWEEN 10 AND 200
            THEN paco2_raw
        ELSE NULL
    END AS paco2

FROM abg_raw

WHERE ph_raw BETWEEN 6.8 AND 7.8
  AND paco2_raw BETWEEN 10 AND 200;

CREATE INDEX tmp_eicu_l24_abg_events_stay_time_idx
    ON tmp_eicu_l24_abg_events (
        patientunitstayid,
        offset_min
    );

ANALYZE tmp_eicu_l24_abg_events;


-- =========================================================
-- STEP 4. Select the eligibility-defining paired ABG
--
-- Window: ICU -12 h through ICU +6 h.
-- Select the closest complete pair first, then apply the
-- hypercapnic-acidosis thresholds.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_eligibility_bg
ON COMMIT PRESERVE ROWS AS

SELECT *

FROM (

    SELECT DISTINCT ON (b.patientunitstayid)

        b.uniquepid,
        b.patienthealthsystemstayid,
        b.patientunitstayid,

        b.age,
        b.gender,
        b.female,

        b.unitdischargeoffset,
        b.hospitaldischargeoffset,
        b.unitdischargestatus,
        b.hospitaldischargestatus,

        a.offset_min AS eligibility_bg_offset_min,
        a.ph AS eligibility_ph,
        a.paco2 AS eligibility_pco2,

        CASE
            WHEN a.offset_min < 0 THEN 'pre_icu'
            WHEN a.offset_min = 0 THEN 'at_icu'
            ELSE 'post_icu'
        END AS eligibility_bg_position,

        ROUND((a.offset_min / 60.0)::numeric, 3)
            AS eligibility_hours_from_icu

    FROM tmp_eicu_l24_basic AS b

    INNER JOIN tmp_eicu_l24_abg_events AS a
        ON a.patientunitstayid = b.patientunitstayid

    WHERE a.offset_min BETWEEN -720 AND 360

    ORDER BY
        b.patientunitstayid,
        ABS(a.offset_min) ASC,
        a.offset_min ASC

) AS selected_bg

WHERE eligibility_ph < 7.35
  AND eligibility_pco2 > 45;

CREATE UNIQUE INDEX tmp_eicu_l24_eligibility_bg_stay_idx
    ON tmp_eicu_l24_eligibility_bg (patientunitstayid);

CREATE INDEX tmp_eicu_l24_eligibility_bg_healthstay_idx
    ON tmp_eicu_l24_eligibility_bg (patienthealthsystemstayid);

ANALYZE tmp_eicu_l24_eligibility_bg;


-- =========================================================
-- STEP 5. Construct the common eligible 24-hour landmark cohort
--
-- At offset +1440 minutes, the patient must remain in the ICU
-- and remain hospitalized.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_cohort
ON COMMIT PRESERVE ROWS AS

SELECT
    b.uniquepid,
    b.patienthealthsystemstayid,
    b.patientunitstayid,

    b.age,
    b.gender,
    b.female,

    b.eligibility_bg_offset_min,
    b.eligibility_bg_position,
    b.eligibility_hours_from_icu,
    b.eligibility_ph,
    b.eligibility_pco2,

    b.unitdischargeoffset,
    b.hospitaldischargeoffset,
    b.unitdischargestatus,
    b.hospitaldischargestatus,

    CASE
        WHEN
               LOWER(TRIM(COALESCE(b.hospitaldischargestatus, '')))
                   LIKE '%expired%'
            OR LOWER(TRIM(COALESCE(b.hospitaldischargestatus, '')))
                   LIKE '%dead%'
            OR LOWER(TRIM(COALESCE(b.hospitaldischargestatus, '')))
                   LIKE '%deceased%'
        THEN 1
        ELSE 0
    END::integer AS hospital_death_flag,

    360::integer AS m12_vital_window_start_min,
    720::integer AS earlier_information_cutoff_min,
    720::integer AS m24_vital_window_start_min,
    1440::integer AS later_information_cutoff_min,
    1440::integer AS landmark_offset_min,
    -360::integer AS laboratory_window_start_min,

    12::integer AS earlier_information_cutoff_hour,
    24::integer AS later_information_cutoff_hour,
    24::integer AS landmark_hour

FROM tmp_eicu_l24_eligibility_bg AS b

WHERE b.unitdischargeoffset IS NOT NULL
  AND b.unitdischargeoffset > 1440
  AND (
        b.hospitaldischargeoffset IS NULL
        OR b.hospitaldischargeoffset > 1440
      );

CREATE UNIQUE INDEX tmp_eicu_l24_cohort_stay_idx
    ON tmp_eicu_l24_cohort (patientunitstayid);

CREATE INDEX tmp_eicu_l24_cohort_healthstay_idx
    ON tmp_eicu_l24_cohort (patienthealthsystemstayid);

ANALYZE tmp_eicu_l24_cohort;


-- ============================================================================
-- C1. ICD evidence for each ORIGINAL landmark stay, not other hospital stays.
-- ============================================================================
CREATE TEMP TABLE tmp_eicuc_dx ON COMMIT PRESERVE ROWS AS
WITH dx AS (
    SELECT c.patientunitstayid,
        d.diagnosisoffset,
        NULLIF(BTRIM(d.icd9code), '') AS raw_code,
        NULLIF(BTRIM(d.diagnosisstring), '') AS dx_label,
        LOWER(BTRIM(COALESCE(d.diagnosispriority, ''))) AS priority,
        NULLIF(BTRIM(d.icd9code), '') IS NOT NULL AS has_code,
        LOWER(BTRIM(COALESCE(d.diagnosispriority, ''))) = 'primary' AS is_primary,
        COALESCE(d.icd9code, '') ~* E'(^|[^0-9A-Z])(491\\.20|J44\\.9|491\\.21|J44\\.1)([^0-9A-Z]|$)'
            AS is_copd_eligibility,
        COALESCE(d.icd9code, '') ~* E'(^|[^0-9A-Z])(491\\.21|J44\\.1)([^0-9A-Z]|$)'
            AS is_aecopd_explicit,
        COALESCE(d.icd9code, '') ~* E'(^|[^0-9A-Z])(491\\.22|J44\\.0)([^0-9A-Z]|$)'
            AS is_acute_copd_infection,
        COALESCE(d.icd9code, '') ~* E'(^|[^0-9A-Z])(518\\.81|518\\.84|J96\\.0[012]?|J96\\.2[012]?)([^0-9A-Z]|$)'
            AS is_arf,
        COALESCE(d.icd9code, '') ~* E'(^|[^0-9A-Z])(518\\.84|J96\\.2[012]?)([^0-9A-Z]|$)'
            AS is_acute_on_chronic_rf
    FROM tmp_eicu_l24_cohort AS c
    INNER JOIN eicu_crd.diagnosis AS d
        ON d.patientunitstayid = c.patientunitstayid
), classified AS (
    SELECT dx.*,
        is_aecopd_explicit OR is_acute_copd_infection AS is_acute_copd_related,
        is_aecopd_explicit OR is_arf AS is_explicit_aecopd_or_arf,
        CONCAT(COALESCE(raw_code, '[no ICD]'), ' | ', COALESCE(dx_label, '[no label]')) AS code_and_label
    FROM dx
), g AS (
    SELECT patientunitstayid,
        COUNT(*) AS dx_n,
        COUNT(*) FILTER (WHERE has_code) AS coded_n,
        COUNT(*) FILTER (WHERE diagnosisoffset <= 1440) AS dx_by24_n,
        COUNT(*) FILTER (WHERE has_code AND diagnosisoffset <= 1440) AS coded_by24_n,
        COUNT(*) FILTER (WHERE diagnosisoffset > 1440) AS dx_after24_n,
        COUNT(*) FILTER (WHERE diagnosisoffset IS NULL) AS dx_missing_offset_n,
        COUNT(*) FILTER (WHERE is_primary) AS primary_n,
        COUNT(*) FILTER (WHERE is_primary AND has_code) AS primary_coded_n,
        COUNT(*) FILTER (WHERE is_primary AND diagnosisoffset <= 1440) AS primary_by24_n,
        COUNT(*) FILTER (WHERE is_primary AND has_code AND diagnosisoffset <= 1440) AS primary_coded_by24_n,
        COUNT(*) FILTER (WHERE is_primary AND diagnosisoffset > 1440) AS primary_after24_n,
        COUNT(DISTINCT dx_label) FILTER (WHERE is_primary) AS primary_distinct_label_n,
        COUNT(DISTINCT dx_label) FILTER (WHERE is_primary AND diagnosisoffset <= 1440) AS primary_by24_distinct_label_n,
        COUNT(*) FILTER (WHERE priority = 'major') AS major_n,
        COUNT(*) FILTER (WHERE priority = 'other') AS other_n,
        COUNT(*) FILTER (WHERE priority NOT IN ('primary','major','other')) AS priority_unclassified_n,
        MIN(diagnosisoffset) FILTER (WHERE is_copd_eligibility) AS first_copd_code_offset,
        MIN(diagnosisoffset) FILTER (WHERE is_aecopd_explicit) AS first_aecopd_code_offset,
        MIN(diagnosisoffset) FILTER (WHERE is_arf) AS first_arf_code_offset,
        MIN(diagnosisoffset) FILTER (WHERE is_primary) AS first_primary_dx_offset,
        STRING_AGG(DISTINCT code_and_label, '; ' ORDER BY code_and_label)
            FILTER (WHERE is_primary) AS primary_code_label_list,
        STRING_AGG(DISTINCT code_and_label, '; ' ORDER BY code_and_label)
            FILTER (WHERE is_primary AND diagnosisoffset <= 1440) AS primary_by24_code_label_list,
        STRING_AGG(DISTINCT raw_code, '; ' ORDER BY raw_code)
            FILTER (WHERE is_copd_eligibility) AS copd_code_list,
        STRING_AGG(DISTINCT raw_code, '; ' ORDER BY raw_code)
            FILTER (WHERE is_acute_copd_related) AS acute_copd_code_list,
        STRING_AGG(DISTINCT raw_code, '; ' ORDER BY raw_code)
            FILTER (WHERE is_arf) AS arf_code_list,
        BOOL_OR(is_copd_eligibility) FILTER (WHERE has_code) AS copd_eligibility_any,
        BOOL_OR(is_aecopd_explicit) FILTER (WHERE has_code) AS aecopd_explicit_any,
        BOOL_OR(is_acute_copd_infection) FILTER (WHERE has_code) AS acute_copd_infection_any,
        BOOL_OR(is_arf) FILTER (WHERE has_code) AS arf_any,
        BOOL_OR(is_acute_on_chronic_rf) FILTER (WHERE has_code) AS acute_on_chronic_rf_any,
        BOOL_OR(is_acute_copd_related) FILTER (WHERE has_code) AS acute_copd_related_any,
        BOOL_OR(is_explicit_aecopd_or_arf) FILTER (WHERE has_code) AS explicit_aecopd_or_arf_any,
        BOOL_OR(is_copd_eligibility) FILTER (WHERE has_code AND diagnosisoffset <= 1440) AS copd_eligibility_by24,
        BOOL_OR(is_aecopd_explicit) FILTER (WHERE has_code AND diagnosisoffset <= 1440) AS aecopd_explicit_by24,
        BOOL_OR(is_acute_copd_infection) FILTER (WHERE has_code AND diagnosisoffset <= 1440) AS acute_copd_infection_by24,
        BOOL_OR(is_arf) FILTER (WHERE has_code AND diagnosisoffset <= 1440) AS arf_by24,
        BOOL_OR(is_acute_on_chronic_rf) FILTER (WHERE has_code AND diagnosisoffset <= 1440) AS acute_on_chronic_rf_by24,
        BOOL_OR(is_acute_copd_related) FILTER (WHERE has_code AND diagnosisoffset <= 1440) AS acute_copd_related_by24,
        BOOL_OR(is_explicit_aecopd_or_arf) FILTER (WHERE has_code AND diagnosisoffset <= 1440) AS explicit_aecopd_or_arf_by24,
        BOOL_OR(is_copd_eligibility) FILTER (WHERE has_code AND is_primary) AS copd_eligibility_primary_any,
        BOOL_OR(is_aecopd_explicit) FILTER (WHERE has_code AND is_primary) AS aecopd_explicit_primary_any,
        BOOL_OR(is_acute_copd_infection) FILTER (WHERE has_code AND is_primary) AS acute_copd_infection_primary_any,
        BOOL_OR(is_arf) FILTER (WHERE has_code AND is_primary) AS arf_primary_any,
        BOOL_OR(is_acute_on_chronic_rf) FILTER (WHERE has_code AND is_primary) AS acute_on_chronic_rf_primary_any,
        BOOL_OR(is_acute_copd_related) FILTER (WHERE has_code AND is_primary) AS acute_copd_related_primary_any,
        BOOL_OR(is_explicit_aecopd_or_arf) FILTER (WHERE has_code AND is_primary) AS explicit_aecopd_or_arf_primary_any,
        BOOL_OR(is_copd_eligibility) FILTER (WHERE has_code AND is_primary AND diagnosisoffset <= 1440) AS copd_eligibility_primary_by24,
        BOOL_OR(is_aecopd_explicit) FILTER (WHERE has_code AND is_primary AND diagnosisoffset <= 1440) AS aecopd_explicit_primary_by24,
        BOOL_OR(is_acute_copd_infection) FILTER (WHERE has_code AND is_primary AND diagnosisoffset <= 1440) AS acute_copd_infection_primary_by24,
        BOOL_OR(is_arf) FILTER (WHERE has_code AND is_primary AND diagnosisoffset <= 1440) AS arf_primary_by24,
        BOOL_OR(is_acute_on_chronic_rf) FILTER (WHERE has_code AND is_primary AND diagnosisoffset <= 1440) AS acute_on_chronic_rf_primary_by24,
        BOOL_OR(is_acute_copd_related) FILTER (WHERE has_code AND is_primary AND diagnosisoffset <= 1440) AS acute_copd_related_primary_by24,
        BOOL_OR(is_explicit_aecopd_or_arf) FILTER (WHERE has_code AND is_primary AND diagnosisoffset <= 1440) AS explicit_aecopd_or_arf_primary_by24
    FROM classified
    GROUP BY patientunitstayid
)
SELECT c.patientunitstayid,
    COALESCE(g.dx_n,0) AS diagnosis_n_rows,
    COALESCE(g.coded_n,0) AS diagnosis_n_nonblank_icd_rows,
    COALESCE(g.dx_by24_n,0) AS diagnosis_by24_n_rows,
    COALESCE(g.coded_by24_n,0) AS diagnosis_by24_n_nonblank_icd_rows,
    COALESCE(g.dx_after24_n,0) AS diagnosis_after24_n_rows,
    COALESCE(g.dx_missing_offset_n,0) AS diagnosis_missing_offset_n_rows,
    COALESCE(g.primary_n,0) AS diagnosis_primary_n_rows,
    COALESCE(g.primary_coded_n,0) AS diagnosis_primary_n_nonblank_icd_rows,
    COALESCE(g.primary_by24_n,0) AS diagnosis_primary_by24_n_rows,
    COALESCE(g.primary_coded_by24_n,0) AS diagnosis_primary_by24_n_nonblank_icd_rows,
    COALESCE(g.primary_after24_n,0) AS diagnosis_primary_after24_n_rows,
    COALESCE(g.primary_distinct_label_n,0) AS diagnosis_primary_distinct_label_n,
    COALESCE(g.primary_by24_distinct_label_n,0) AS diagnosis_primary_by24_distinct_label_n,
    COALESCE(g.major_n,0) AS diagnosis_major_n_rows,
    COALESCE(g.other_n,0) AS diagnosis_other_n_rows,
    COALESCE(g.priority_unclassified_n,0) AS diagnosis_priority_unclassified_n_rows,
    g.first_copd_code_offset, g.first_aecopd_code_offset, g.first_arf_code_offset,
    g.first_primary_dx_offset,
    g.primary_code_label_list, g.primary_by24_code_label_list,
    g.copd_code_list, g.acute_copd_code_list, g.arf_code_list,
    CASE WHEN g.coded_n > 0 THEN g.copd_eligibility_any::integer END AS copd_eligibility_any_flag,
    CASE WHEN g.coded_n > 0 THEN g.aecopd_explicit_any::integer END AS aecopd_explicit_any_flag,
    CASE WHEN g.coded_n > 0 THEN g.acute_copd_infection_any::integer END AS acute_copd_infection_any_flag,
    CASE WHEN g.coded_n > 0 THEN g.arf_any::integer END AS arf_any_flag,
    CASE WHEN g.coded_n > 0 THEN g.acute_on_chronic_rf_any::integer END AS acute_on_chronic_rf_any_flag,
    CASE WHEN g.coded_n > 0 THEN g.acute_copd_related_any::integer END AS acute_copd_related_any_flag,
    CASE WHEN g.coded_n > 0 THEN g.explicit_aecopd_or_arf_any::integer END AS explicit_aecopd_or_arf_any_flag,
    CASE WHEN g.coded_by24_n > 0 THEN g.copd_eligibility_by24::integer END AS copd_eligibility_by24_flag,
    CASE WHEN g.coded_by24_n > 0 THEN g.aecopd_explicit_by24::integer END AS aecopd_explicit_by24_flag,
    CASE WHEN g.coded_by24_n > 0 THEN g.acute_copd_infection_by24::integer END AS acute_copd_infection_by24_flag,
    CASE WHEN g.coded_by24_n > 0 THEN g.arf_by24::integer END AS arf_by24_flag,
    CASE WHEN g.coded_by24_n > 0 THEN g.acute_on_chronic_rf_by24::integer END AS acute_on_chronic_rf_by24_flag,
    CASE WHEN g.coded_by24_n > 0 THEN g.acute_copd_related_by24::integer END AS acute_copd_related_by24_flag,
    CASE WHEN g.coded_by24_n > 0 THEN g.explicit_aecopd_or_arf_by24::integer END AS explicit_aecopd_or_arf_by24_flag,
    CASE WHEN g.primary_coded_n > 0 THEN g.copd_eligibility_primary_any::integer END AS copd_eligibility_primary_any_flag,
    CASE WHEN g.primary_coded_n > 0 THEN g.aecopd_explicit_primary_any::integer END AS aecopd_explicit_primary_any_flag,
    CASE WHEN g.primary_coded_n > 0 THEN g.acute_copd_infection_primary_any::integer END AS acute_copd_infection_primary_any_flag,
    CASE WHEN g.primary_coded_n > 0 THEN g.arf_primary_any::integer END AS arf_primary_any_flag,
    CASE WHEN g.primary_coded_n > 0 THEN g.acute_on_chronic_rf_primary_any::integer END AS acute_on_chronic_rf_primary_any_flag,
    CASE WHEN g.primary_coded_n > 0 THEN g.acute_copd_related_primary_any::integer END AS acute_copd_related_primary_any_flag,
    CASE WHEN g.primary_coded_n > 0 THEN g.explicit_aecopd_or_arf_primary_any::integer END AS explicit_aecopd_or_arf_primary_any_flag,
    CASE WHEN g.primary_coded_by24_n > 0 THEN g.copd_eligibility_primary_by24::integer END AS copd_eligibility_primary_by24_flag,
    CASE WHEN g.primary_coded_by24_n > 0 THEN g.aecopd_explicit_primary_by24::integer END AS aecopd_explicit_primary_by24_flag,
    CASE WHEN g.primary_coded_by24_n > 0 THEN g.acute_copd_infection_primary_by24::integer END AS acute_copd_infection_primary_by24_flag,
    CASE WHEN g.primary_coded_by24_n > 0 THEN g.arf_primary_by24::integer END AS arf_primary_by24_flag,
    CASE WHEN g.primary_coded_by24_n > 0 THEN g.acute_on_chronic_rf_primary_by24::integer END AS acute_on_chronic_rf_primary_by24_flag,
    CASE WHEN g.primary_coded_by24_n > 0 THEN g.acute_copd_related_primary_by24::integer END AS acute_copd_related_primary_by24_flag,
    CASE WHEN g.primary_coded_by24_n > 0 THEN g.explicit_aecopd_or_arf_primary_by24::integer END AS explicit_aecopd_or_arf_primary_by24_flag
FROM tmp_eicu_l24_cohort AS c
LEFT JOIN g ON g.patientunitstayid = c.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicuc_dx_idx ON tmp_eicuc_dx (patientunitstayid);
ANALYZE tmp_eicuc_dx;

-- ============================================================================
-- C2. APACHE admission diagnosis documentation, with raw labels retained.
-- Official admissiondx entries can be recorded through 36h; by24 is separate.
-- Use admitdxname when present, otherwise the leaf of admitdxpath; retain
-- the path to review administrative/category nodes and ambiguous labels.
-- Explicit text indicators are only provisional candidates, not gold standards.
-- ============================================================================
CREATE TEMP TABLE tmp_eicuc_admissiondx ON COMMIT PRESERVE ROWS AS
WITH raw AS (
    SELECT c.patientunitstayid,
        a.admitdxenteredoffset,
        NULLIF(BTRIM(a.admitdxpath), '') AS dx_path,
        NULLIF(BTRIM(a.admitdxname), '') AS dx_name,
        COALESCE(NULLIF(BTRIM(a.admitdxname), ''),
                 NULLIF(BTRIM(REGEXP_REPLACE(COALESCE(a.admitdxpath,''), '^.*[|]', '')), '')) AS label
    FROM tmp_eicu_l24_cohort AS c
    INNER JOIN eicu_crd.admissiondx AS a
        ON a.patientunitstayid = c.patientunitstayid
), tagged AS (
    SELECT raw.*,
        (LOWER(label) ~ '(^|[^a-z0-9])aecopd([^a-z0-9]|$)'
          OR (LOWER(label) ~ '(^|[^a-z0-9])copd([^a-z0-9]|$)|chronic obstructive pulmonary disease'
              AND LOWER(label) LIKE '%exacerb%')) AS is_explicit_aecopd,
        (LOWER(label) LIKE '%respiratory failure%'
            AND LOWER(label) ~ '(^|[^a-z0-9])acute([^a-z0-9]|$)') AS is_explicit_arf,
        (LOWER(label) LIKE '%respiratory failure%') AS is_rf_label
    FROM raw
), g AS (
    SELECT patientunitstayid,
        COUNT(*) AS n_rows,
        COUNT(label) AS n_label_rows,
        COUNT(*) FILTER (WHERE admitdxenteredoffset <= 1440) AS n_by24_rows,
        COUNT(label) FILTER (WHERE admitdxenteredoffset <= 1440) AS n_by24_label_rows,
        COUNT(*) FILTER (WHERE admitdxenteredoffset > 1440) AS n_after24_rows,
        COUNT(*) FILTER (WHERE admitdxenteredoffset IS NULL) AS n_missing_offset_rows,
        COUNT(DISTINCT label) AS distinct_labels_n,
        COUNT(DISTINCT label) FILTER (WHERE admitdxenteredoffset <= 1440) AS distinct_by24_labels_n,
        MIN(admitdxenteredoffset) AS first_offset,
        MAX(admitdxenteredoffset) AS last_offset,
        STRING_AGG(DISTINCT label, '; ' ORDER BY label) AS label_list,
        STRING_AGG(DISTINCT label, '; ' ORDER BY label)
            FILTER (WHERE admitdxenteredoffset <= 1440) AS by24_label_list,
        STRING_AGG(DISTINCT dx_path, '; ' ORDER BY dx_path) AS path_list,
        BOOL_OR(is_explicit_aecopd) FILTER (WHERE label IS NOT NULL) AS aecopd_text,
        BOOL_OR(is_explicit_arf) FILTER (WHERE label IS NOT NULL) AS arf_text,
        BOOL_OR(is_rf_label) FILTER (WHERE label IS NOT NULL) AS rf_text,
        BOOL_OR(is_explicit_aecopd OR is_explicit_arf) FILTER (WHERE label IS NOT NULL) AS aecopd_or_arf_text,
        BOOL_OR(is_explicit_aecopd) FILTER (WHERE label IS NOT NULL AND admitdxenteredoffset <= 1440) AS aecopd_by24_text,
        BOOL_OR(is_explicit_arf) FILTER (WHERE label IS NOT NULL AND admitdxenteredoffset <= 1440) AS arf_by24_text,
        BOOL_OR(is_explicit_aecopd OR is_explicit_arf) FILTER (WHERE label IS NOT NULL AND admitdxenteredoffset <= 1440) AS aecopd_or_arf_by24_text
    FROM tagged
    GROUP BY patientunitstayid
)
SELECT c.patientunitstayid,
    COALESCE(g.n_rows,0) AS admissiondx_n_rows,
    COALESCE(g.n_label_rows,0) AS admissiondx_n_label_rows,
    COALESCE(g.n_by24_rows,0) AS admissiondx_by24_n_rows,
    COALESCE(g.n_by24_label_rows,0) AS admissiondx_by24_n_label_rows,
    COALESCE(g.n_after24_rows,0) AS admissiondx_after24_n_rows,
    COALESCE(g.n_missing_offset_rows,0) AS admissiondx_missing_offset_n_rows,
    COALESCE(g.distinct_labels_n,0) AS admissiondx_distinct_label_n,
    COALESCE(g.distinct_by24_labels_n,0) AS admissiondx_by24_distinct_label_n,
    g.first_offset AS admissiondx_first_entered_offset,
    g.last_offset AS admissiondx_last_entered_offset,
    g.label_list AS admissiondx_label_list,
    g.by24_label_list AS admissiondx_by24_label_list,
    g.path_list AS admissiondx_path_list,
    g.aecopd_text::integer AS admissiondx_aecopd_text_candidate_flag,
    g.arf_text::integer AS admissiondx_arf_text_candidate_flag,
    g.rf_text::integer AS admissiondx_rf_text_candidate_flag,
    g.aecopd_or_arf_text::integer AS admissiondx_aecopd_or_arf_text_candidate_flag,
    g.aecopd_by24_text::integer AS admissiondx_by24_aecopd_text_candidate_flag,
    g.arf_by24_text::integer AS admissiondx_by24_arf_text_candidate_flag,
    g.aecopd_or_arf_by24_text::integer AS admissiondx_by24_aecopd_or_arf_text_candidate_flag
FROM tmp_eicu_l24_cohort AS c
LEFT JOIN g ON g.patientunitstayid = c.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicuc_admissiondx_idx ON tmp_eicuc_admissiondx (patientunitstayid);
ANALYZE tmp_eicuc_admissiondx;

-- ============================================================================
-- C3. Flow: reconstruct early blood-gas availability on the PRE-landmark
-- index population, using the original EICU-06 aggregation / range rules.
-- Same-offset valid pair is not a claim of independently verified arterial
-- specimen identity. Do not select a qualifying abnormal pair preferentially.
-- ============================================================================
CREATE TEMP TABLE tmp_eicuc_early_bg_audit ON COMMIT PRESERVE ROWS AS
WITH raw AS (
    SELECT b.patientunitstayid, lab.labresultoffset AS offset_min,
        MAX(lab.labresult) FILTER (WHERE lab.labnameid = 100090) AS ph_raw,
        MAX(lab.labresult) FILTER (WHERE lab.labnameid = 100086) AS paco2_raw
    FROM tmp_eicu_l24_basic AS b
    INNER JOIN eicu_crd.lab AS lab
        ON lab.patientunitstayid = b.patientunitstayid
       AND lab.labresultoffset BETWEEN -720 AND 360
       AND lab.labnameid IN (100090,100086)
    WHERE lab.labresult IS NOT NULL
    GROUP BY b.patientunitstayid, lab.labresultoffset
), cleaned AS (
    SELECT raw.*,
        CASE WHEN ph_raw BETWEEN 6.8 AND 7.8 THEN ph_raw END AS ph,
        CASE WHEN paco2_raw BETWEEN 10 AND 200 THEN paco2_raw END AS paco2
    FROM raw
), by_stay AS (
    SELECT patientunitstayid,
        COUNT(*) AS raw_offset_n,
        COUNT(ph) AS valid_ph_offset_n,
        COUNT(paco2) AS valid_paco2_offset_n,
        COUNT(*) FILTER (WHERE ph IS NOT NULL OR paco2 IS NOT NULL) AS valid_component_offset_n,
        COUNT(*) FILTER (WHERE ph IS NOT NULL AND paco2 IS NOT NULL) AS complete_pair_offset_n
    FROM cleaned
    GROUP BY patientunitstayid
), closest AS (
    SELECT DISTINCT ON (patientunitstayid)
        patientunitstayid, offset_min, ph, paco2
    FROM cleaned
    WHERE ph IS NOT NULL AND paco2 IS NOT NULL
    ORDER BY patientunitstayid, ABS(offset_min), offset_min
)
SELECT b.patientunitstayid,
    COALESCE(s.raw_offset_n,0) AS raw_offset_n,
    COALESCE(s.valid_ph_offset_n,0) AS valid_ph_offset_n,
    COALESCE(s.valid_paco2_offset_n,0) AS valid_paco2_offset_n,
    COALESCE(s.valid_component_offset_n,0) AS valid_component_offset_n,
    COALESCE(s.complete_pair_offset_n,0) AS complete_pair_offset_n,
    x.offset_min AS closest_pair_offset,
    x.ph AS closest_pair_ph, x.paco2 AS closest_pair_paco2,
    COALESCE(x.ph < 7.35 AND x.paco2 > 45,FALSE) AS closest_pair_acidotic
FROM tmp_eicu_l24_basic AS b
LEFT JOIN by_stay AS s ON s.patientunitstayid = b.patientunitstayid
LEFT JOIN closest AS x ON x.patientunitstayid = b.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicuc_early_bg_audit_idx ON tmp_eicuc_early_bg_audit (patientunitstayid);
ANALYZE tmp_eicuc_early_bg_audit;

-- ============================================================================
-- C4. For ALL acidotic patients, derive raw overlapping 24-h exit flags and
-- a mutually exclusive reporting category. Compare EXACTLY with Step 5.
-- Death may be documented at ICU discharge or hospital discharge.
-- Known alive is separate from the original non-death coding convention.
-- ============================================================================
CREATE TEMP TABLE tmp_eicuc_l24_reasons ON COMMIT PRESERVE ROWS AS
WITH flags AS (
    SELECT e.patientunitstayid,
        e.unitdischargeoffset, e.hospitaldischargeoffset,
        e.unitdischargestatus, e.hospitaldischargestatus,
        COALESCE(e.unitdischargeoffset <= 1440,FALSE) AS icu_exit_by24,
        COALESCE(e.hospitaldischargeoffset <= 1440,FALSE) AS hosp_exit_by24,
        (LOWER(BTRIM(COALESCE(e.unitdischargestatus,''))) LIKE '%expired%'
            OR LOWER(BTRIM(COALESCE(e.unitdischargestatus,''))) LIKE '%dead%'
            OR LOWER(BTRIM(COALESCE(e.unitdischargestatus,''))) LIKE '%deceased%') AS icu_dead,
        (LOWER(BTRIM(COALESCE(e.hospitaldischargestatus,''))) LIKE '%expired%'
            OR LOWER(BTRIM(COALESCE(e.hospitaldischargestatus,''))) LIKE '%dead%'
            OR LOWER(BTRIM(COALESCE(e.hospitaldischargestatus,''))) LIKE '%deceased%') AS hosp_dead,
        LOWER(BTRIM(COALESCE(e.unitdischargestatus,''))) = 'alive' AS icu_known_alive,
        LOWER(BTRIM(COALESCE(e.hospitaldischargestatus,''))) = 'alive' AS hosp_known_alive,
        COALESCE(e.unitdischargeoffset > 1440,FALSE)
            AND (e.hospitaldischargeoffset IS NULL OR e.hospitaldischargeoffset > 1440) AS original_pass,
        c.patientunitstayid IS NOT NULL AS actual_final_member
    FROM tmp_eicu_l24_eligibility_bg AS e
    LEFT JOIN tmp_eicu_l24_cohort AS c ON c.patientunitstayid = e.patientunitstayid
), reasons AS (
    SELECT flags.*,
        icu_exit_by24 AND icu_dead AS icu_death_by24,
        hosp_exit_by24 AND hosp_dead AS hosp_death_by24,
        (icu_exit_by24 AND icu_dead) OR (hosp_exit_by24 AND hosp_dead) AS any_death_by24,
        hosp_exit_by24 AND NOT hosp_dead AS hosp_nondeath_exit_by24,
        icu_exit_by24 AND NOT icu_dead AS icu_nondeath_exit_by24,
        hosp_exit_by24 AND hosp_known_alive AS hosp_alive_exit_by24,
        icu_exit_by24 AND icu_known_alive AS icu_alive_exit_by24
    FROM flags
)
SELECT reasons.*,
    CASE
        WHEN original_pass THEN 'eligible'
        WHEN any_death_by24 THEN 'death_by24'
        WHEN hosp_exit_by24 THEN 'hospital_exit_by24_without_documented_death'
        WHEN icu_exit_by24 THEN 'icu_exit_by24_without_documented_death_or_hosp_exit'
        WHEN unitdischargeoffset IS NULL THEN 'missing_icu_discharge_offset'
        ELSE 'other_failure'
    END AS exclusive_reason
FROM reasons;

CREATE UNIQUE INDEX tmp_eicuc_l24_reasons_idx ON tmp_eicuc_l24_reasons (patientunitstayid);
ANALYZE tmp_eicuc_l24_reasons;

-- ============================================================================
-- C5. Cohort-wide counts. Do not assume original 44/38/312 are mutually
-- exclusive or that upstream ICD and dictionary populations are identical.
-- ============================================================================
CREATE TEMP TABLE tmp_eicuc_flow ON COMMIT PRESERVE ROWS AS
WITH adult AS (
    SELECT COUNT(*) AS n_adult_copd_stays,
        COUNT(*) FILTER (WHERE p.unitvisitnumber = 1) AS n_adult_first_unit_stays,
        COUNT(*) FILTER (WHERE p.age IS NULL OR p.age !~ '^[0-9]+$') AS n_age_fallback_adult_stays
    FROM tmp_eicu_l24_copd_stays AS c
    INNER JOIN eicu_crd.patient AS p ON p.patientunitstayid = c.patientunitstayid
    WHERE (CASE WHEN p.age ~ '^[0-9]+$' THEN p.age::integer ELSE 90 END) BETWEEN 18 AND 120
), indexed AS (
    SELECT COUNT(*) AS n_index,
        COUNT(*) FILTER (WHERE b.uniquepid IS NULL OR BTRIM(b.uniquepid) = '') AS n_index_missing_uniquepid
    FROM tmp_eicu_l24_basic AS b
), bg AS (
    SELECT COUNT(*) FILTER (WHERE b.raw_offset_n > 0) AS n_raw_component,
        COUNT(*) FILTER (WHERE b.raw_offset_n = 0) AS n_no_raw_component,
        COUNT(*) FILTER (WHERE b.valid_component_offset_n > 0) AS n_valid_component,
        COUNT(*) FILTER (WHERE b.raw_offset_n > 0 AND b.valid_component_offset_n = 0) AS n_invalid_only,
        COUNT(*) FILTER (WHERE b.valid_ph_offset_n > 0 AND b.valid_paco2_offset_n = 0) AS n_valid_ph_only,
        COUNT(*) FILTER (WHERE b.valid_paco2_offset_n > 0 AND b.valid_ph_offset_n = 0) AS n_valid_paco2_only,
        COUNT(*) FILTER (WHERE b.valid_ph_offset_n > 0 AND b.valid_paco2_offset_n > 0 AND b.complete_pair_offset_n = 0) AS n_valid_separate_offsets_only,
        COUNT(*) FILTER (WHERE b.complete_pair_offset_n > 0) AS n_complete_pair,
        COUNT(*) FILTER (WHERE b.complete_pair_offset_n = 0) AS n_no_complete_pair,
        COUNT(*) FILTER (WHERE b.closest_pair_acidotic) AS n_recomputed_acidotic,
        COUNT(*) FILTER (WHERE b.closest_pair_acidotic IS DISTINCT FROM (e.patientunitstayid IS NOT NULL)) AS n_acidotic_membership_mismatch,
        COUNT(*) FILTER (WHERE e.patientunitstayid IS NOT NULL AND
            (b.closest_pair_offset IS DISTINCT FROM e.eligibility_bg_offset_min OR
             b.closest_pair_ph IS DISTINCT FROM e.eligibility_ph OR
             b.closest_pair_paco2 IS DISTINCT FROM e.eligibility_pco2)) AS n_acidotic_pair_value_mismatch
    FROM tmp_eicuc_early_bg_audit AS b
    LEFT JOIN tmp_eicu_l24_eligibility_bg AS e ON e.patientunitstayid = b.patientunitstayid
), pair_step3 AS (
    SELECT COUNT(DISTINCT patientunitstayid) AS n_step3_complete_pair
    FROM tmp_eicu_l24_abg_events WHERE offset_min BETWEEN -720 AND 360
), l24 AS (
    SELECT COUNT(*) AS n_acidotic,
        COUNT(*) FILTER (WHERE NOT original_pass) AS n_excluded,
        COUNT(*) FILTER (WHERE original_pass) AS n_pass,
        COUNT(*) FILTER (WHERE original_pass IS DISTINCT FROM actual_final_member) AS n_membership_mismatch,
        COUNT(*) FILTER (WHERE any_death_by24) AS n_death_raw,
        COUNT(*) FILTER (WHERE icu_death_by24) AS n_icu_death_raw,
        COUNT(*) FILTER (WHERE hosp_death_by24) AS n_hosp_death_raw,
        COUNT(*) FILTER (WHERE icu_death_by24 AND hosp_death_by24) AS n_both_death_sources,
        COUNT(*) FILTER (WHERE hosp_exit_by24) AS n_hosp_exit_raw,
        COUNT(*) FILTER (WHERE icu_exit_by24) AS n_icu_exit_raw,
        COUNT(*) FILTER (WHERE hosp_nondeath_exit_by24) AS n_hosp_nondeath_exit_raw,
        COUNT(*) FILTER (WHERE icu_nondeath_exit_by24) AS n_icu_nondeath_exit_raw,
        COUNT(*) FILTER (WHERE hosp_alive_exit_by24) AS n_hosp_alive_exit_raw,
        COUNT(*) FILTER (WHERE icu_alive_exit_by24) AS n_icu_alive_exit_raw,
        COUNT(*) FILTER (WHERE any_death_by24 AND hosp_nondeath_exit_by24) AS n_death_hosp_nondeath_overlap,
        COUNT(*) FILTER (WHERE any_death_by24 AND icu_nondeath_exit_by24) AS n_death_icu_nondeath_overlap,
        COUNT(*) FILTER (WHERE hosp_nondeath_exit_by24 AND icu_nondeath_exit_by24) AS n_hosp_icu_nondeath_overlap,
        COUNT(*) FILTER (WHERE any_death_by24 AND hosp_nondeath_exit_by24 AND icu_nondeath_exit_by24) AS n_all_three_nondeath_scheme_overlap,
        COUNT(*) FILTER (WHERE any_death_by24::integer + hosp_nondeath_exit_by24::integer + icu_nondeath_exit_by24::integer > 1) AS n_overlap_nondeath_scheme,
        COUNT(*) FILTER (WHERE any_death_by24 OR hosp_nondeath_exit_by24 OR icu_nondeath_exit_by24) AS n_union_nondeath_scheme,
        COUNT(*) FILTER (WHERE any_death_by24::integer + hosp_alive_exit_by24::integer + icu_alive_exit_by24::integer > 1) AS n_overlap_alive_scheme,
        COUNT(*) FILTER (WHERE any_death_by24 OR hosp_alive_exit_by24 OR icu_alive_exit_by24) AS n_union_alive_scheme,
        COUNT(*) FILTER (WHERE unitdischargeoffset IS NULL) AS n_missing_icu_offset,
        COUNT(*) FILTER (WHERE hospitaldischargeoffset IS NULL) AS n_missing_hosp_offset,
        COUNT(*) FILTER (WHERE hosp_exit_by24 AND NOT hosp_dead AND NOT hosp_known_alive) AS n_hosp_exit_unknown_status,
        COUNT(*) FILTER (WHERE icu_exit_by24 AND NOT icu_dead AND NOT icu_known_alive) AS n_icu_exit_unknown_status,
        COUNT(*) FILTER (WHERE exclusive_reason = 'death_by24') AS n_death_exclusive,
        COUNT(*) FILTER (WHERE exclusive_reason = 'hospital_exit_by24_without_documented_death') AS n_hosp_exit_exclusive,
        COUNT(*) FILTER (WHERE exclusive_reason = 'icu_exit_by24_without_documented_death_or_hosp_exit') AS n_icu_exit_exclusive,
        COUNT(*) FILTER (WHERE exclusive_reason = 'missing_icu_discharge_offset') AS n_missing_icu_offset_exclusive,
        COUNT(*) FILTER (WHERE exclusive_reason = 'other_failure') AS n_other_exclusive
    FROM tmp_eicuc_l24_reasons
), f AS (
    SELECT COUNT(*) AS n_final,
        COUNT(DISTINCT patientunitstayid) AS n_final_unique_stays,
        COUNT(DISTINCT patienthealthsystemstayid) AS n_final_unique_hosp_stays,
        COUNT(DISTINCT uniquepid) AS n_final_unique_patients,
        COUNT(*) FILTER (WHERE hospital_death_flag = 1) AS n_all_hosp_deaths,
        COUNT(*) FILTER (WHERE hospital_death_flag = 1 AND hospitaldischargeoffset > landmark_offset_min
             AND hospitaldischargeoffset <= landmark_offset_min + 40320) AS n_28d_deaths,
        COUNT(*) FILTER (WHERE hospitaldischargeoffset IS NULL) AS n_final_missing_hosp_offset,
        COUNT(*) FILTER (WHERE NULLIF(BTRIM(hospitaldischargestatus),'') IS NULL) AS n_final_missing_hosp_status,
        COUNT(*) FILTER (WHERE unitdischargeoffset IS NULL) AS n_final_missing_icu_offset
    FROM tmp_eicu_l24_cohort
)
SELECT
    adult.n_adult_copd_stays AS flow_n_adult_copd_icu,
    adult.n_adult_first_unit_stays AS flow_n_adult_copd_unitvisit1,
    adult.n_adult_copd_stays - adult.n_adult_first_unit_stays AS flow_n_excluded_nonfirst_unitvisit,
    adult.n_adult_first_unit_stays - indexed.n_index AS flow_n_excluded_repeat_patient,
    adult.n_adult_copd_stays - indexed.n_index AS flow_n_nonindex_stays,
    adult.n_age_fallback_adult_stays AS flow_n_adult_stays_age_fallback,
    indexed.n_index AS flow_n_index,
    indexed.n_index_missing_uniquepid AS flow_n_index_missing_uniquepid,
    bg.n_raw_component AS flow_n_any_raw_early_bg_component,
    bg.n_no_raw_component AS flow_n_no_raw_early_bg_component,
    bg.n_valid_component AS flow_n_any_valid_early_bg_component,
    bg.n_invalid_only AS flow_n_invalid_only_early_bg,
    bg.n_valid_ph_only AS flow_n_valid_ph_only,
    bg.n_valid_paco2_only AS flow_n_valid_paco2_only,
    bg.n_valid_separate_offsets_only AS flow_n_valid_separate_offsets_only,
    bg.n_complete_pair AS flow_n_complete_early_bg_pair,
    bg.n_no_complete_pair AS flow_n_no_complete_early_bg_pair,
    pair_step3.n_step3_complete_pair AS flow_n_step3_complete_early_pair,
    bg.n_complete_pair - l24.n_acidotic AS flow_n_nearest_pair_not_acidotic,
    bg.n_recomputed_acidotic AS flow_n_recomputed_acidotic,
    bg.n_acidotic_membership_mismatch AS flow_acidotic_membership_mismatch,
    bg.n_acidotic_pair_value_mismatch AS flow_acidotic_pair_value_mismatch,
    l24.n_acidotic AS flow_n_hypercapnic_acidosis,
    l24.n_excluded AS flow_n_excluded_l24,
    l24.n_death_raw AS flow_n_death_by24_raw,
    l24.n_icu_death_raw AS flow_n_icu_death_by24_raw,
    l24.n_hosp_death_raw AS flow_n_hosp_death_by24_raw,
    l24.n_both_death_sources AS flow_n_both_death_sources,
    l24.n_hosp_exit_raw AS flow_n_hosp_exit_by24_raw,
    l24.n_icu_exit_raw AS flow_n_icu_exit_by24_raw,
    l24.n_hosp_nondeath_exit_raw AS flow_n_hosp_nondeath_exit_by24_raw,
    l24.n_icu_nondeath_exit_raw AS flow_n_icu_nondeath_exit_by24_raw,
    l24.n_hosp_alive_exit_raw AS flow_n_hosp_known_alive_exit_by24_raw,
    l24.n_icu_alive_exit_raw AS flow_n_icu_known_alive_exit_by24_raw,
    l24.n_death_raw + l24.n_hosp_nondeath_exit_raw + l24.n_icu_nondeath_exit_raw AS flow_n_raw_sum_nondeath_scheme,
    l24.n_death_hosp_nondeath_overlap AS flow_n_death_hosp_nondeath_overlap,
    l24.n_death_icu_nondeath_overlap AS flow_n_death_icu_nondeath_overlap,
    l24.n_hosp_icu_nondeath_overlap AS flow_n_hosp_icu_nondeath_overlap,
    l24.n_all_three_nondeath_scheme_overlap AS flow_n_all_three_nondeath_overlap,
    l24.n_overlap_nondeath_scheme AS flow_n_overlapping_nondeath_scheme,
    l24.n_union_nondeath_scheme AS flow_n_union_nondeath_scheme,
    l24.n_death_raw + l24.n_hosp_alive_exit_raw + l24.n_icu_alive_exit_raw AS flow_n_raw_sum_known_alive_scheme,
    l24.n_overlap_alive_scheme AS flow_n_overlapping_known_alive_scheme,
    l24.n_union_alive_scheme AS flow_n_union_known_alive_scheme,
    l24.n_missing_icu_offset AS flow_n_acidotic_missing_icu_offset,
    l24.n_missing_hosp_offset AS flow_n_acidotic_missing_hosp_offset,
    l24.n_hosp_exit_unknown_status AS flow_n_hosp_exit_unknown_status,
    l24.n_icu_exit_unknown_status AS flow_n_icu_exit_unknown_status,
    l24.n_death_exclusive AS flow_n_death_by24_exclusive,
    l24.n_hosp_exit_exclusive AS flow_n_hosp_exit_by24_exclusive,
    l24.n_icu_exit_exclusive AS flow_n_icu_exit_by24_exclusive,
    l24.n_missing_icu_offset_exclusive AS flow_n_missing_icu_offset_exclusive,
    l24.n_other_exclusive AS flow_n_other_failure_exclusive,
    f.n_final AS flow_n_final,
    f.n_final_unique_stays AS flow_n_final_unique_stay,
    f.n_final_unique_hosp_stays AS flow_n_final_unique_hosp_stay,
    f.n_final_unique_patients AS flow_n_final_unique_patient,
    f.n_all_hosp_deaths AS flow_n_all_hosp_deaths,
    f.n_28d_deaths AS flow_n_28d_deaths,
    f.n_final_missing_hosp_offset AS flow_n_final_missing_hosp_offset,
    f.n_final_missing_hosp_status AS flow_n_final_missing_hosp_status,
    f.n_final_missing_icu_offset AS flow_n_final_missing_icu_offset,
    -- All balance/mismatch QC columns should be zero.
    indexed.n_index - bg.n_complete_pair - bg.n_no_complete_pair AS flow_bg_pair_balance,
    bg.n_no_complete_pair - bg.n_no_raw_component - bg.n_invalid_only - bg.n_valid_ph_only
        - bg.n_valid_paco2_only - bg.n_valid_separate_offsets_only AS flow_no_pair_reason_balance,
    bg.n_complete_pair - pair_step3.n_step3_complete_pair AS flow_step3_pair_balance,
    l24.n_membership_mismatch AS flow_l24_membership_mismatch,
    l24.n_pass - f.n_final AS flow_l24_pass_balance,
    l24.n_excluded - l24.n_death_exclusive - l24.n_hosp_exit_exclusive - l24.n_icu_exit_exclusive
        - l24.n_missing_icu_offset_exclusive - l24.n_other_exclusive AS flow_l24_reason_balance,
    l24.n_acidotic - l24.n_excluded - f.n_final AS flow_total_balance
FROM adult CROSS JOIN indexed CROSS JOIN bg CROSS JOIN pair_step3 CROSS JOIN l24 CROSS JOIN f;

-- ============================================================================
-- C6. One result set, one row per final 24-h risk-set stay. Original outcome
-- formula copied from EICU-01 (28 days after landmark, not all hospital deaths).
-- The APACHE text flags below are candidates for manual label review only.
-- ============================================================================
CREATE TEMP TABLE tmp_eicuc_result ON COMMIT PRESERVE ROWS AS
WITH context AS (
    SELECT c.patientunitstayid, p.hospitalid, p.unittype, p.unitadmitsource,
        p.unitstaytype, p.hospitaladmitsource, p.hospitaladmitoffset,
        p.unitdischargelocation, p.hospitaldischargelocation,
        NULLIF(BTRIM(p.apacheadmissiondx),'') AS apache_admission_dx
    FROM tmp_eicu_l24_cohort AS c
    INNER JOIN eicu_crd.patient AS p ON p.patientunitstayid = c.patientunitstayid
), context_tagged AS (
    SELECT context.*,
        (LOWER(apache_admission_dx) ~ '(^|[^a-z0-9])aecopd([^a-z0-9]|$)'
          OR (LOWER(apache_admission_dx) ~ '(^|[^a-z0-9])copd([^a-z0-9]|$)|chronic obstructive pulmonary disease'
              AND LOWER(apache_admission_dx) LIKE '%exacerb%')) AS apache_aecopd_text,
        (LOWER(apache_admission_dx) LIKE '%respiratory failure%'
              AND LOWER(apache_admission_dx) ~ '(^|[^a-z0-9])acute([^a-z0-9]|$)') AS apache_arf_text,
        (LOWER(apache_admission_dx) LIKE '%respiratory failure%') AS apache_rf_text
    FROM context
)
SELECT c.uniquepid, c.patienthealthsystemstayid, c.patientunitstayid,
    x.hospitalid, c.age, c.gender, c.female,
    x.unittype, x.unitadmitsource, x.unitstaytype, x.hospitaladmitsource,
    x.hospitaladmitoffset, x.unitdischargelocation, x.hospitaldischargelocation,
    x.apache_admission_dx,
    x.apache_aecopd_text::integer AS apache_aecopd_text_candidate_flag,
    x.apache_arf_text::integer AS apache_arf_text_candidate_flag,
    x.apache_rf_text::integer AS apache_rf_text_candidate_flag,
    (x.apache_aecopd_text OR x.apache_arf_text)::integer AS apache_aecopd_or_arf_text_candidate_flag,
    c.eligibility_bg_offset_min, c.eligibility_ph, c.eligibility_pco2,
    c.unitdischargeoffset, c.hospitaldischargeoffset, c.unitdischargestatus, c.hospitaldischargestatus,
    c.hospital_death_flag AS hospital_mortality,
    CASE WHEN c.hospital_death_flag = 1 AND c.hospitaldischargeoffset IS NOT NULL
        AND c.hospitaldischargeoffset > c.landmark_offset_min
        AND c.hospitaldischargeoffset <= c.landmark_offset_min + 40320
        THEN 1 ELSE 0 END::integer AS death_28d_after_landmark,
    d.diagnosis_n_rows,
    d.diagnosis_n_nonblank_icd_rows,
    d.diagnosis_by24_n_rows,
    d.diagnosis_by24_n_nonblank_icd_rows,
    d.diagnosis_after24_n_rows,
    d.diagnosis_missing_offset_n_rows,
    d.diagnosis_primary_n_rows,
    d.diagnosis_primary_n_nonblank_icd_rows,
    d.diagnosis_primary_by24_n_rows,
    d.diagnosis_primary_by24_n_nonblank_icd_rows,
    d.diagnosis_primary_after24_n_rows,
    d.diagnosis_primary_distinct_label_n,
    d.diagnosis_primary_by24_distinct_label_n,
    d.diagnosis_major_n_rows,
    d.diagnosis_other_n_rows,
    d.diagnosis_priority_unclassified_n_rows,
    d.first_copd_code_offset,
    d.first_aecopd_code_offset,
    d.first_arf_code_offset,
    d.first_primary_dx_offset,
    d.primary_code_label_list,
    d.primary_by24_code_label_list,
    d.copd_code_list,
    d.acute_copd_code_list,
    d.arf_code_list,
    d.copd_eligibility_any_flag,
    d.aecopd_explicit_any_flag,
    d.acute_copd_infection_any_flag,
    d.arf_any_flag,
    d.acute_on_chronic_rf_any_flag,
    d.acute_copd_related_any_flag,
    d.explicit_aecopd_or_arf_any_flag,
    d.copd_eligibility_by24_flag,
    d.aecopd_explicit_by24_flag,
    d.acute_copd_infection_by24_flag,
    d.arf_by24_flag,
    d.acute_on_chronic_rf_by24_flag,
    d.acute_copd_related_by24_flag,
    d.explicit_aecopd_or_arf_by24_flag,
    d.copd_eligibility_primary_any_flag,
    d.aecopd_explicit_primary_any_flag,
    d.acute_copd_infection_primary_any_flag,
    d.arf_primary_any_flag,
    d.acute_on_chronic_rf_primary_any_flag,
    d.acute_copd_related_primary_any_flag,
    d.explicit_aecopd_or_arf_primary_any_flag,
    d.copd_eligibility_primary_by24_flag,
    d.aecopd_explicit_primary_by24_flag,
    d.acute_copd_infection_primary_by24_flag,
    d.arf_primary_by24_flag,
    d.acute_on_chronic_rf_primary_by24_flag,
    d.acute_copd_related_primary_by24_flag,
    d.explicit_aecopd_or_arf_primary_by24_flag,
    a.admissiondx_n_rows,
    a.admissiondx_n_label_rows,
    a.admissiondx_by24_n_rows,
    a.admissiondx_by24_n_label_rows,
    a.admissiondx_after24_n_rows,
    a.admissiondx_missing_offset_n_rows,
    a.admissiondx_distinct_label_n,
    a.admissiondx_by24_distinct_label_n,
    a.admissiondx_first_entered_offset,
    a.admissiondx_last_entered_offset,
    a.admissiondx_label_list,
    a.admissiondx_by24_label_list,
    a.admissiondx_path_list,
    a.admissiondx_aecopd_text_candidate_flag,
    a.admissiondx_arf_text_candidate_flag,
    a.admissiondx_rf_text_candidate_flag,
    a.admissiondx_aecopd_or_arf_text_candidate_flag,
    a.admissiondx_by24_aecopd_text_candidate_flag,
    a.admissiondx_by24_arf_text_candidate_flag,
    a.admissiondx_by24_aecopd_or_arf_text_candidate_flag,
    f.*
FROM tmp_eicu_l24_cohort AS c
LEFT JOIN context_tagged AS x ON x.patientunitstayid = c.patientunitstayid
LEFT JOIN tmp_eicuc_dx AS d ON d.patientunitstayid = c.patientunitstayid
LEFT JOIN tmp_eicuc_admissiondx AS a ON a.patientunitstayid = c.patientunitstayid
CROSS JOIN tmp_eicuc_flow AS f;

-- Fail rather than silently export multiplied rows.
CREATE UNIQUE INDEX tmp_eicuc_result_idx ON tmp_eicuc_result (patientunitstayid);

SELECT * FROM tmp_eicuc_result
ORDER BY uniquepid, patienthealthsystemstayid, patientunitstayid;
