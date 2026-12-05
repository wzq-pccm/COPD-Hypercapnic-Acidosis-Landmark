-- ============================================================================
-- 05 | eICU-CRD: Demographic and supplementary descriptive data
-- Database: eICU-CRD v2.0 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original EICU-05.txt (demographic source fields), with cohort
-- selection aligned to module 01 and revision EICU-A. Steps 1-5 reproduce
-- their executable cohort rules, using module-specific temporary table names.
-- The historical query used three local dictionary categories (COPD, AECOPD,
-- and chronic bronchitis), a text-based age filter, and DISTINCT ON (uniquepid)
-- without an explicit ordering. It was not restricted to the common landmark
-- cohort. This cohort-aligned revision replaces that selection procedure.
--
-- Required relations (schema eicu_crd): diagnosis, patient, lab.
-- The historical import uses a local labnameid column (pH = 100090,
-- PaCO2 = 100086); verify the mapping in the local import. A database without
-- this column requires a verified equivalent mapping. No local diagnosis
-- dictionary is required. Same-offset blood-gas pairing does not independently
-- establish arterial origin.
--
-- Execution: run the entire standalone script in one PostgreSQL session.
-- Stop on errors; all intermediate tables are session-local. Final output:
-- one row per eligible 24-h landmark ICU stay, with the original 15 columns.
-- Suggested local export: EICU-05.csv or EICU-05.xlsx, all rows.
--
-- R0 requires race (patient.ethnicity) for descriptive race/ethnicity summaries.
-- Merge only race by patientunitstayid after verifying unique and identical
-- stay sets against module 01. Retain age and gender from module 01, hospitalid
-- from module 02, and CCI from module 04. Raw age and other supplementary
-- fields are retained here for historical output compatibility, not to replace
-- primary predictors. The raw age field may contain nonnumeric or masked age.
--
-- This is a cohort-aligned revision, not a verified reproduction of the
-- historical demographic lookup or data integration. Compare raw race values
-- and missingness at the individual-stay level against the original integrated
-- landmark data before adopting the new output. Reference QC on the study
-- snapshot: 9868 selected index stays, 2504 acidosis-eligible stays, 2112
-- landmark stays/patients. After the original R race grouping, expected counts:
-- Asian 10, Black 171, Hispanic/Latino 63, White 1511, Other/Unknown 357.
-- Aggregate agreement alone does not establish row-level agreement. Investigate
-- differences rather than forcing the published counts.
--
-- Data governance: keep all patient-level exports and identifiers private.
-- Publish extraction code only, not credentialed patient-level outputs.
-- ============================================================================

-- Optional session settings
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';

-- =========================================================
-- STEP 0. Remove only this module's session-local temporary tables
-- =========================================================

DROP TABLE IF EXISTS pg_temp.tmp_eicu_demo24_final;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_demo24_cohort;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_demo24_eligibility_bg;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_demo24_abg_events;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_demo24_basic;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_demo24_copd_stays;


-- =========================================================
-- STEP 1. Identify COPD-related ICU stays using direct ICD codes
--
-- Direct ICD definition used in all revision modules (EICU-A through E-v2):
--   COPD:   ICD-9-CM 491.20 or ICD-10-CM J44.9
--   AECOPD: ICD-9-CM 491.21 or ICD-10-CM J44.1
--
-- IMPORTANT:
--   * The diagnosis-code predicate is identical to module 01.
--   * Matching remains at patientunitstayid level; the index-stay, blood-gas,
--     and landmark rules below are copied from module 01, replacing the
--     historical demographic lookup.
--   * No local dictionary schema is queried.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_demo24_copd_stays
ON COMMIT PRESERVE ROWS AS

SELECT DISTINCT
    dia.patientunitstayid

FROM eicu_crd.diagnosis AS dia

WHERE COALESCE(dia.icd9code, '')
      ~* E'(^|[^0-9A-Z])(491\\.20|J44\\.9|491\\.21|J44\\.1)([^0-9A-Z]|$)';

CREATE UNIQUE INDEX tmp_eicu_demo24_copd_stays_idx
    ON tmp_eicu_demo24_copd_stays (patientunitstayid);

ANALYZE tmp_eicu_demo24_copd_stays;


-- =========================================================
-- STEP 2. Select one index ICU stay per unique patient
-- before applying blood-gas eligibility
--
-- This preserves the established eICU cohort convention:
--   age 18-120;
--   unitvisitnumber = 1;
--   one ICU stay per uniquepid, using the smallest eligible patientunitstayid.
--   Historical age fallback: any nonnumeric or NULL age is mapped to 90;
--   this is not restricted to the masked age category. Preserve for replication.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_demo24_basic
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

INNER JOIN tmp_eicu_demo24_copd_stays AS copd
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

CREATE UNIQUE INDEX tmp_eicu_demo24_basic_unitstay_idx
    ON tmp_eicu_demo24_basic (patientunitstayid);

CREATE INDEX tmp_eicu_demo24_basic_healthstay_idx
    ON tmp_eicu_demo24_basic (patienthealthsystemstayid);

CREATE INDEX tmp_eicu_demo24_basic_uniquepid_idx
    ON tmp_eicu_demo24_basic (uniquepid);

ANALYZE tmp_eicu_demo24_basic;


-- =========================================================
-- STEP 3. Extract complete paired ABGs needed for eligibility
-- and both information cutoffs
--
-- Broad extraction window:
--   ICU -12 h through ICU +24 h
--   offset -720 through +1440 minutes.
--
-- Study-specific laboratory identifier mapping (local labnameid column):
-- pH labnameid:    100090
-- PaCO2 labnameid: 100086
-- Validate these identifiers in the local data import before running.
-- Same-offset pairing and MAX across duplicate values reproduce the original
-- extraction. Arterial origin cannot be independently verified here.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_demo24_abg_events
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

    FROM tmp_eicu_demo24_basic AS b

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

CREATE INDEX tmp_eicu_demo24_abg_events_stay_time_idx
    ON tmp_eicu_demo24_abg_events (
        patientunitstayid,
        offset_min
    );

ANALYZE tmp_eicu_demo24_abg_events;


-- =========================================================
-- STEP 4. Select the eligibility-defining paired ABG
--
-- Window: ICU -12 h through ICU +6 h.
-- Select the closest complete pair first, then apply the
-- hypercapnic-acidosis thresholds.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_demo24_eligibility_bg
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

    FROM tmp_eicu_demo24_basic AS b

    INNER JOIN tmp_eicu_demo24_abg_events AS a
        ON a.patientunitstayid = b.patientunitstayid

    WHERE a.offset_min BETWEEN -720 AND 360

    ORDER BY
        b.patientunitstayid,
        ABS(a.offset_min) ASC,
        a.offset_min ASC

) AS selected_bg

WHERE eligibility_ph < 7.35
  AND eligibility_pco2 > 45;

CREATE UNIQUE INDEX tmp_eicu_demo24_eligibility_bg_stay_idx
    ON tmp_eicu_demo24_eligibility_bg (patientunitstayid);

CREATE INDEX tmp_eicu_demo24_eligibility_bg_healthstay_idx
    ON tmp_eicu_demo24_eligibility_bg (patienthealthsystemstayid);

ANALYZE tmp_eicu_demo24_eligibility_bg;


-- =========================================================
-- STEP 5. Construct the common eligible 24-hour landmark cohort
--
-- Preserve the historical eligibility predicate: unitdischargeoffset > 1440
-- and hospitaldischargeoffset is NULL or > 1440. A missing ICU offset is
-- ineligible; a missing hospital offset is allowed. Do not impose a new
-- death-status or offset filter here. Module 09 audits death and departures.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_demo24_cohort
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

FROM tmp_eicu_demo24_eligibility_bg AS b

WHERE b.unitdischargeoffset IS NOT NULL
  AND b.unitdischargeoffset > 1440
  AND (
        b.hospitaldischargeoffset IS NULL
        OR b.hospitaldischargeoffset > 1440
      );

CREATE UNIQUE INDEX tmp_eicu_demo24_cohort_stay_idx
    ON tmp_eicu_demo24_cohort (patientunitstayid);

CREATE INDEX tmp_eicu_demo24_cohort_healthstay_idx
    ON tmp_eicu_demo24_cohort (patienthealthsystemstayid);

ANALYZE tmp_eicu_demo24_cohort;


-- =========================================================
-- STEP 6. Retrieve demographics for the selected landmark stays
-- =========================================================
-- Retrieve source attributes from the same patientunitstayid, not an
-- arbitrary admission for the same patient. Confirm the other identifiers
-- as part of the join. The left join retains the full landmark cohort.
-- No race/ethnicity recoding or missing-value substitution is performed.

CREATE TEMP TABLE tmp_eicu_demo24_final
ON COMMIT PRESERVE ROWS AS
SELECT
    c.patientunitstayid,
    pat.age,
    pat.gender,
    pat.admissionheight AS height,
    pat.ethnicity AS race,
    pat.admissionweight AS weight,
    pat.unittype AS unittype,
    pat.hospitaladmittime24 AS hospitaladmittime24,
    pat.hospitaladmitoffset AS hospitaladmitoffset,
    pat.hospitaldischargetime24 AS hospitaldischargetime24,
    pat.hospitaldischargeoffset AS hospitaldischargeoffset,
    pat.unitadmittime24 AS unitadmittime24,
    pat.unitdischargetime24 AS unitdischargetime24,
    pat.unitdischargeoffset AS unitdischargeoffset,
    pat.hospitaldischargeyear AS hospitaldischargeyear
FROM tmp_eicu_demo24_cohort AS c
LEFT JOIN eicu_crd.patient AS pat
    ON pat.patientunitstayid = c.patientunitstayid
   AND pat.patienthealthsystemstayid IS NOT DISTINCT FROM c.patienthealthsystemstayid
   AND pat.uniquepid IS NOT DISTINCT FROM c.uniquepid;

CREATE UNIQUE INDEX tmp_eicu_demo24_final_stay_idx
    ON tmp_eicu_demo24_final (patientunitstayid);

ANALYZE tmp_eicu_demo24_final;


-- =========================================================
-- STEP 7. Final output (original demographic column names and order)
-- =========================================================

SELECT
    patientunitstayid,
    age,
    gender,
    height,
    race,
    weight,
    unittype,
    hospitaladmittime24,
    hospitaladmitoffset,
    hospitaldischargetime24,
    hospitaldischargeoffset,
    unitadmittime24,
    unitdischargetime24,
    unitdischargeoffset,
    hospitaldischargeyear
FROM tmp_eicu_demo24_final
ORDER BY patientunitstayid;

-- =========================================================
-- Optional QC (run separately in the same session after the main query)
-- =========================================================
-- SELECT (SELECT COUNT(*) FROM tmp_eicu_demo24_basic) AS index_stays,
--        (SELECT COUNT(*) FROM tmp_eicu_demo24_eligibility_bg) AS eligible_stays,
--        (SELECT COUNT(*) FROM tmp_eicu_demo24_cohort) AS cohort_n,
--        (SELECT COUNT(DISTINCT uniquepid) FROM tmp_eicu_demo24_cohort) AS unique_patients,
--        COUNT(*) AS output_n,
--        COUNT(DISTINCT patientunitstayid) AS unique_stays,
--        COUNT(*) FILTER (WHERE race IS NULL) AS missing_race
-- FROM tmp_eicu_demo24_final;
-- Expected counts: 9868, 2504, 2112, 2112, 2112, 2112 (first six columns).
--
-- SELECT COUNT(*) FILTER (WHERE pat.patientunitstayid IS NULL) AS unmatched_source_rows
-- FROM tmp_eicu_demo24_cohort AS c
-- LEFT JOIN eicu_crd.patient AS pat
--     ON pat.patientunitstayid = c.patientunitstayid
--    AND pat.patienthealthsystemstayid IS NOT DISTINCT FROM c.patienthealthsystemstayid
--    AND pat.uniquepid IS NOT DISTINCT FROM c.uniquepid;
-- Expected unmatched_source_rows: 0.
--
-- If module 01 was executed in this same session, compare all three actual
-- identifiers (not just counts) before combining the exports:
-- SELECT COUNT(*) AS mismatched_keys
-- FROM (
--     (SELECT uniquepid, patienthealthsystemstayid, patientunitstayid
--      FROM pg_temp.tmp_eicu_l24_cohort
--      EXCEPT
--      SELECT uniquepid, patienthealthsystemstayid, patientunitstayid
--      FROM pg_temp.tmp_eicu_demo24_cohort)
--     UNION ALL
--     (SELECT uniquepid, patienthealthsystemstayid, patientunitstayid
--      FROM pg_temp.tmp_eicu_demo24_cohort
--      EXCEPT
--      SELECT uniquepid, patienthealthsystemstayid, patientunitstayid
--      FROM pg_temp.tmp_eicu_l24_cohort)
-- ) AS differences;
-- Expected mismatched_keys: 0.
-- Compare raw race values with the historical integrated dataset locally.
-- Do not publish patient-level exports or identifiers.
