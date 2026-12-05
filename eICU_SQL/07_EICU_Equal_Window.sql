-- ============================================================================
-- 07 | eICU-CRD: Equal-width observation-window sensitivity analysis
-- Database: eICU-CRD v2.0 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: revision module EICU-A_Equal_Window.sql. The executable SQL and
-- seven-column output schema are retained exactly. This script is standalone:
-- execute the entire file in ONE PostgreSQL session with execution configured
-- to stop on error. No temporary table from a preceding module is required.
-- Cleanup is scoped to pg_temp.
--
-- COPD ascertainment: direct diagnosis-code matching at patientunitstayid level
-- using ICD-9-CM 491.20/491.21 and ICD-10-CM J44.9/J44.1. No local diagnosis
-- dictionary is queried. The downstream index-stay, blood-gas and landmark
-- rules are unchanged from the revision source and match module 01.
--
-- Required source relations:
--   eicu_crd.patient, eicu_crd.diagnosis, eicu_crd.lab,
--   eicu_crd.vitalperiodic.
-- The historical study extraction identifies pH and PaCO2 using labnameid
-- 100090 and 100086, respectively. Preserve and document the local eICU data
-- representation used for reproduction; do not silently substitute an
-- unverified laboratory mapping.
--
-- Cohort: the common 24-hour landmark risk set used by the primary analysis.
-- The original step numbering is retained for cross-reference. Steps 1-5
-- rebuild the study cohort; step 7 extracts recorded vital-sign events through
-- +24 h. No additional eligibility criterion is introduced by this module.
--
-- Purpose: Supplementary Table S15. The original earlier model already uses
-- HR and SpO2 medians over (6, 12] h after ICU admission. This sensitivity
-- analysis replaces only the later model's HR and SpO2 medians from the
-- original (12, 24] h window with medians over an equal-width (18, 24] h
-- window. All other predictor definitions and the earlier model remain
-- unchanged. R4 refits the later model and evaluates paired performance.
-- Equal window widths do not imply equal measurement counts or real-time data
-- availability. Times are database observation offsets.
--
-- HR validity range: 20-250 beats/min.
-- SpO2 validity range: 30-100 percent.
-- Counts are counts of non-NULL values in the original vitalperiodic rows,
-- not necessarily counts of distinct observation offsets. If no eligible
-- value exists, the median is NULL and the corresponding count is zero.
--
-- Output: one row per landmark stay, seven columns:
--   uniquepid, patienthealthsystemstayid, patientunitstayid,
--   m24_hr_median_18_24h, m24_hr_n_18_24h,
--   m24_spo2_median_18_24h, m24_spo2_n_18_24h.
-- Export ALL rows to EICU-A.xlsx for the current R0 input contract. R0 checks
-- exact cohort membership and prefixes the four new fields with a__; R4 uses
-- the two medians as replacement predictors and the counts for source QC.
-- Do not overwrite the primary (12, 24] h variables in the source data.
--
-- Study-snapshot QC targets (not selection criteria): 2,112 rows with unique
-- patientunitstayid values; HR observed in 2,084 stays and SpO2 in 2,069
-- stays (28 and 43 missing, respectively). The exact three-identifier set must
-- match module 01. R4 additionally checks that each (18, 24] h count is an
-- integer between zero and the corresponding original (12, 24] h count, and
-- that a median is present if and only if the new count is positive.
-- Investigate discrepancies before proceeding to model fitting.
--
-- Data governance: the result contains credentialed patient-level records.
-- Keep all exports, identifiers and intermediate data local. Publish code,
-- not patient-level output.
-- ============================================================================

-- Optional session settings (same as original EICU-01)
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';

-- =========================================================
-- STEP 0. Remove only this task's temporary tables if they exist
-- =========================================================

DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_vital_events_all;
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


-- =========================================================
-- STEP 7. Extract all vital-sign events from ICU admission
-- through +24 h
--
-- Source: vitalperiodic
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_vital_events_all
ON COMMIT PRESERVE ROWS AS

SELECT
    c.patientunitstayid,
    vp.observationoffset::integer AS offset_min,

    CASE
        WHEN vp.heartrate BETWEEN 20 AND 250
            THEN vp.heartrate::numeric
        ELSE NULL
    END AS heart_rate,

    CASE
        WHEN vp.respiration BETWEEN 2 AND 80
            THEN vp.respiration::numeric
        ELSE NULL
    END AS resp_rate,

    CASE
        WHEN vp.sao2 BETWEEN 30 AND 100
            THEN vp.sao2::numeric
        ELSE NULL
    END AS spo2

FROM tmp_eicu_l24_cohort AS c

INNER JOIN eicu_crd.vitalperiodic AS vp
    ON vp.patientunitstayid = c.patientunitstayid
   AND vp.observationoffset BETWEEN 0 AND 1440

WHERE vp.heartrate IS NOT NULL
   OR vp.respiration IS NOT NULL
   OR vp.sao2 IS NOT NULL;

CREATE INDEX tmp_eicu_l24_vital_events_all_stay_time_idx
    ON tmp_eicu_l24_vital_events_all (
        patientunitstayid,
        offset_min
    );

ANALYZE tmp_eicu_l24_vital_events_all;


-- =========================================================
-- STEP A. Extract equal-width (18, 24] h HR and SpO2 summaries
--
-- Reuse the original vital events, cleaning rules and median function.
-- Keep every original landmark stay: apply the time predicates in the
-- LEFT JOIN, not in WHERE. Do not change the original 12-h predictors.
-- =========================================================

SELECT
    c.uniquepid,
    c.patienthealthsystemstayid,
    c.patientunitstayid,

    PERCENTILE_CONT(0.5) WITHIN GROUP (
        ORDER BY v.heart_rate
    ) FILTER (
        WHERE v.heart_rate IS NOT NULL
    ) AS m24_hr_median_18_24h,

    COUNT(v.heart_rate)::integer AS m24_hr_n_18_24h,

    PERCENTILE_CONT(0.5) WITHIN GROUP (
        ORDER BY v.spo2
    ) FILTER (
        WHERE v.spo2 IS NOT NULL
    ) AS m24_spo2_median_18_24h,

    COUNT(v.spo2)::integer AS m24_spo2_n_18_24h

FROM tmp_eicu_l24_cohort AS c

LEFT JOIN tmp_eicu_l24_vital_events_all AS v
    ON v.patientunitstayid = c.patientunitstayid
   AND v.offset_min > 1080
   AND v.offset_min <= c.later_information_cutoff_min

GROUP BY
    c.uniquepid,
    c.patienthealthsystemstayid,
    c.patientunitstayid

ORDER BY
    c.uniquepid,
    c.patienthealthsystemstayid,
    c.patientunitstayid;
