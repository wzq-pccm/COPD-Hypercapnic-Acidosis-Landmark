-- ============================================================================
-- 07 | MIMIC-IV: Equal-width observation-window sensitivity analysis
-- Database: MIMIC-IV v3.1 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: revision module MIMIC-A_Equal_Window.sql. The original
-- executable extraction and seven-column output schema are retained.
-- This script is standalone. Execute the entire file in ONE PostgreSQL
-- session with execution configured to stop on error. No temporary table
-- from a preceding module is required. Cleanup is scoped to pg_temp.
--
-- Required source relations:
--   mimiciv_hosp.diagnoses_icd, mimiciv_hosp.admissions;
--   mimiciv_derived.icustay_detail, mimiciv_derived.age, mimiciv_derived.bg,
--   mimiciv_derived.vitalsign.
-- These derived concepts must already exist. Their historical generation
-- version is not recorded in the supplied script; document local versions.
--
-- Cohort: the original common 24-hour landmark risk set. Steps 1-5 and 7
-- retain the executable logic of module 01. The original step numbering
-- is retained for cross-reference; step 6 is not needed for this extraction.
-- All eligible stays remain in the result, even if HR or SpO2 is missing.
--
-- Purpose: Supplementary Table S15. The original earlier model already uses
-- HR and SpO2 medians over (6, 12] h after ICU admission. The sensitivity
-- analysis replaces only the later model's (12, 24] h HR and SpO2 medians
-- with medians over (18, 24] h, using the same source and aggregation rules.
-- The earlier fit and all other predictor definitions remain unchanged;
-- R4 refits the later model and evaluates paired performance differences.
-- Equal window widths do not imply equal measurement counts or real-time
-- availability. Times refer to recorded charttime, not verified entry time.
-- No new eligibility criterion, imputation, carry-forward, or filtering.
-- Counts refer to non-NULL values in derived vital-sign event rows. If none
-- qualify, the corresponding median is NULL and its count is zero.
--
-- Output: one row per landmark stay, seven columns. Export ALL rows of the
-- final SELECT, including NULL medians, to MIMIC-A.xlsx for the current R0
-- input contract. A CSV export can also be kept locally but requires an
-- appropriate import or conversion step before using the current R0.
-- R0 matches identifiers to the primary data and prefixes new fields with
-- a__; R4 uses the two median fields as predictors and counts for source QC.
-- Do not overwrite the original wider-window variables in the primary data.
--
-- Study-snapshot QC targets (not new selection criteria): 1,009 unique
-- stays/patients; HR observed in 1,006 and SpO2 observed in 1,003 stays;
-- 3 and 6 missing, respectively. The exact identifier set must match module
-- 01. Per stay and variable, the new count must not exceed the original
-- (12, 24] h count; a median is present if and only if its count is positive.
-- Investigate discrepancies before proceeding to R analysis.
--
-- Data governance: the result contains credentialed patient-level records.
-- Keep all exports, identifiers and intermediate data local. Publish code,
-- not the patient-level output.
-- ============================================================================

-- Optional session settings (same as original MIMIC-01)
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';

-- =========================================================
-- STEP 0. Remove only this task's temporary tables if they exist
-- =========================================================

DROP TABLE IF EXISTS pg_temp.tmp_l24_vital_events_all;
DROP TABLE IF EXISTS pg_temp.tmp_l24_cohort;
DROP TABLE IF EXISTS pg_temp.tmp_l24_eligibility_bg;
DROP TABLE IF EXISTS pg_temp.tmp_l24_bg_events;
DROP TABLE IF EXISTS pg_temp.tmp_l24_basic;
DROP TABLE IF EXISTS pg_temp.tmp_l24_copd_hadm;

-- =========================================================
-- STEP 1. Identify COPD-related hospital admissions
-- =========================================================

CREATE TEMP TABLE tmp_l24_copd_hadm
ON COMMIT PRESERVE ROWS AS

SELECT DISTINCT
    hadm_id

FROM mimiciv_hosp.diagnoses_icd

WHERE
    (
        icd_version = 9
        AND icd_code IN (
            '49120',
            '49121',
            '49122',
            '4918',
            '4919',
            '4928',
            '496'
        )
    )
    OR
    (
        icd_version = 10
        AND icd_code IN (
            'J440',
            'J441',
            'J448',
            'J449',
            'J430',
            'J431',
            'J432',
            'J438',
            'J439'
        )
    );

CREATE UNIQUE INDEX tmp_l24_copd_hadm_idx
    ON tmp_l24_copd_hadm (hadm_id);

ANALYZE tmp_l24_copd_hadm;


-- =========================================================
-- STEP 2. Select the first eligible ICU stay from the earliest
-- COPD-related hospitalization for each patient
-- =========================================================

CREATE TEMP TABLE tmp_l24_basic
ON COMMIT PRESERVE ROWS AS

SELECT DISTINCT ON (icu.subject_id)

    icu.subject_id,
    icu.stay_id,
    icu.hadm_id,

    icu.icu_intime,
    icu.icu_outtime,

    age.age,

    icu.gender,

    CASE
        WHEN icu.gender = 'F' THEN 1
        WHEN icu.gender = 'M' THEN 0
        ELSE NULL
    END AS female

FROM mimiciv_derived.icustay_detail AS icu

INNER JOIN mimiciv_derived.age AS age
    ON age.hadm_id = icu.hadm_id

INNER JOIN tmp_l24_copd_hadm AS copd
    ON copd.hadm_id = icu.hadm_id

WHERE icu.first_icu_stay = TRUE
  AND age.age BETWEEN 18 AND 120

ORDER BY
    icu.subject_id,
    icu.icu_intime ASC,
    icu.stay_id ASC;

CREATE UNIQUE INDEX tmp_l24_basic_stay_idx
    ON tmp_l24_basic (stay_id);

CREATE INDEX tmp_l24_basic_subject_hadm_idx
    ON tmp_l24_basic (subject_id, hadm_id);

CREATE INDEX tmp_l24_basic_hadm_idx
    ON tmp_l24_basic (hadm_id);

ANALYZE tmp_l24_basic;


-- =========================================================
-- STEP 3. Extract all complete paired blood-gas records needed
-- for eligibility and both information cutoffs
--
-- Broad window:
--   ICU admission -12 hours to ICU admission +24 hours
--
-- pH and PaCO2 must both be present in the same arterial record.
-- The source specimen audit identified 'ART.' as the arterial label.
-- This single filter applies to BOTH initial cohort eligibility
-- and the M12/M24 predictor gases through the shared event table.
-- Records labeled VEN., MIX., CENTRAL VENOUS. or NULL are excluded.
-- =========================================================

CREATE TEMP TABLE tmp_l24_bg_events
ON COMMIT PRESERVE ROWS AS

SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,

    b.icu_intime,
    b.icu_outtime,

    b.age,
    b.gender,
    b.female,

    bg.charttime,
    bg.ph,
    bg.pco2,
    bg.specimen AS bg_specimen

FROM tmp_l24_basic AS b

INNER JOIN mimiciv_derived.bg AS bg
    ON bg.subject_id = b.subject_id
   AND bg.hadm_id = b.hadm_id
   AND bg.charttime BETWEEN
       b.icu_intime - INTERVAL '12 hour'
       AND b.icu_intime + INTERVAL '24 hour'

WHERE bg.ph IS NOT NULL
  AND bg.pco2 IS NOT NULL
  AND bg.specimen = 'ART.';  -- strict documented arterial specimens only

CREATE INDEX tmp_l24_bg_events_stay_time_idx
    ON tmp_l24_bg_events (stay_id, charttime);

ANALYZE tmp_l24_bg_events;


-- =========================================================
-- STEP 4. Select the eligibility-defining paired blood gas
--
-- Eligibility window:
--   ICU admission -12 hours to ICU admission +6 hours
--
-- Important:
--   First select the closest complete ARTERIAL paired blood gas.
--   Then apply the hypercapnic-acidosis criteria.
--   Do not select a venous record first and filter it afterward.
--
-- Tie-breaking:
--   If two records are equally distant from ICU admission,
--   select the earlier record.
-- =========================================================

CREATE TEMP TABLE tmp_l24_eligibility_bg
ON COMMIT PRESERVE ROWS AS

SELECT DISTINCT ON (stay_id)

    subject_id,
    stay_id,
    hadm_id,

    icu_intime,
    icu_outtime,

    age,
    gender,
    female,

    charttime AS eligibility_bg_time,
    ph AS eligibility_ph,
    pco2 AS eligibility_pco2,

    ROUND(
        (
            EXTRACT(
                EPOCH FROM (
                    charttime - icu_intime
                )
            ) / 3600.0
        )::numeric,
        3
    ) AS eligibility_hours_from_icu,

    CASE
        WHEN charttime < icu_intime THEN 'pre_icu'
        WHEN charttime = icu_intime THEN 'at_icu'
        ELSE 'post_icu'
    END AS eligibility_bg_position

FROM tmp_l24_bg_events

WHERE charttime <= icu_intime + INTERVAL '6 hour'

ORDER BY
    stay_id,
    ABS(
        EXTRACT(
            EPOCH FROM (
                charttime - icu_intime
            )
        )
    ) ASC,
    charttime ASC;

-- Apply hypercapnic-acidosis eligibility criteria only after
-- selecting the closest complete paired blood-gas record.
DELETE FROM tmp_l24_eligibility_bg

WHERE eligibility_ph >= 7.35
   OR eligibility_pco2 <= 45;

CREATE UNIQUE INDEX tmp_l24_eligibility_bg_stay_idx
    ON tmp_l24_eligibility_bg (stay_id);

CREATE INDEX tmp_l24_eligibility_bg_hadm_idx
    ON tmp_l24_eligibility_bg (hadm_id);

ANALYZE tmp_l24_eligibility_bg;


-- =========================================================
-- STEP 5. Construct the eligible 24-hour landmark cohort
--
-- At ICU admission +24 hours, the patient must:
--   remain alive, remain hospitalized, and remain in the ICU.
-- =========================================================

CREATE TEMP TABLE tmp_l24_cohort
ON COMMIT PRESERVE ROWS AS

SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,

    a.admittime AS admittime,
    b.icu_intime,
    b.icu_outtime,

    a.dischtime,
    a.deathtime,
    a.hospital_expire_flag,

    b.age,
    b.gender,
    b.female,

    b.eligibility_bg_time,
    b.eligibility_bg_position,
    b.eligibility_hours_from_icu,
    b.eligibility_ph,
    b.eligibility_pco2,

    b.icu_intime + INTERVAL '12 hour'
        AS earlier_information_cutoff_time,

    b.icu_intime + INTERVAL '12 hour'
        AS later_vital_window_start_time,

    b.icu_intime + INTERVAL '24 hour'
        AS later_information_cutoff_time,

    b.icu_intime + INTERVAL '24 hour'
        AS landmark_time,

    b.icu_intime - INTERVAL '6 hour'
        AS laboratory_window_start,

    12::integer AS earlier_information_cutoff_hour,
    24::integer AS later_information_cutoff_hour,
    24::integer AS landmark_hour

FROM tmp_l24_eligibility_bg AS b

INNER JOIN mimiciv_hosp.admissions AS a
    ON a.hadm_id = b.hadm_id

WHERE
    (
        a.deathtime IS NULL
        OR a.deathtime
            > b.icu_intime + INTERVAL '24 hour'
    )
    AND
    (
        a.dischtime IS NULL
        OR a.dischtime
            > b.icu_intime + INTERVAL '24 hour'
    )
    AND
    (
        b.icu_outtime IS NULL
        OR b.icu_outtime
            > b.icu_intime + INTERVAL '24 hour'
    );

CREATE UNIQUE INDEX tmp_l24_cohort_stay_idx
    ON tmp_l24_cohort (stay_id);

CREATE INDEX tmp_l24_cohort_hadm_idx
    ON tmp_l24_cohort (hadm_id);

CREATE INDEX tmp_l24_cohort_subject_hadm_idx
    ON tmp_l24_cohort (subject_id, hadm_id);

ANALYZE tmp_l24_cohort;


-- =========================================================
-- STEP 7. Extract vital-sign events from ICU admission through +24 hours
-- using the original shared source and non-NULL rules
-- =========================================================

CREATE TEMP TABLE tmp_l24_vital_events_all
ON COMMIT PRESERVE ROWS AS

SELECT
    c.subject_id,
    c.stay_id,
    c.hadm_id,

    v.charttime,
    v.heart_rate,
    v.resp_rate,
    v.spo2

FROM tmp_l24_cohort AS c

INNER JOIN mimiciv_derived.vitalsign AS v
    ON v.stay_id = c.stay_id
   AND v.charttime >= c.icu_intime
   AND v.charttime <= c.later_information_cutoff_time

WHERE v.heart_rate IS NOT NULL
   OR v.resp_rate IS NOT NULL
   OR v.spo2 IS NOT NULL;

CREATE INDEX tmp_l24_vital_events_all_stay_time_idx
    ON tmp_l24_vital_events_all (stay_id, charttime);

ANALYZE tmp_l24_vital_events_all;


-- =========================================================
-- STEP A. Final output: equal-width (18, 24] h HR and SpO2 summaries
--
-- Use the same source, non-NULL rules, and median function as
-- the original MIMIC-01. Keep every original landmark stay.
-- The time predicate is placed in the LEFT JOIN, not WHERE,
-- so that a patient without a qualifying measurement remains.
-- =========================================================

SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,

    PERCENTILE_CONT(0.5) WITHIN GROUP (
        ORDER BY v.heart_rate
    ) FILTER (
        WHERE v.heart_rate IS NOT NULL
    ) AS m24_hr_median_18_24h,

    COUNT(v.heart_rate) AS m24_hr_n_18_24h,

    PERCENTILE_CONT(0.5) WITHIN GROUP (
        ORDER BY v.spo2
    ) FILTER (
        WHERE v.spo2 IS NOT NULL
    ) AS m24_spo2_median_18_24h,

    COUNT(v.spo2) AS m24_spo2_n_18_24h

FROM tmp_l24_cohort AS c

LEFT JOIN tmp_l24_vital_events_all AS v
    ON v.stay_id = c.stay_id
   AND v.charttime > c.icu_intime + INTERVAL '18 hour'
   AND v.charttime <= c.later_information_cutoff_time

GROUP BY
    c.subject_id,
    c.hadm_id,
    c.stay_id

ORDER BY
    c.subject_id,
    c.stay_id;
