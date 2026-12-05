-- ============================================================================
-- 08 | MIMIC-IV: Conventional ICU severity score benchmarks
-- Database: MIMIC-IV v3.1 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: revision module MIMIC-B_Severity_Scores.sql. The executable
-- extraction, source score values, component points and output schema are
-- retained. This script is standalone. Execute the entire file in ONE
-- PostgreSQL session, stopping on error. All required temporary tables are
-- created here; cleanup is scoped to pg_temp. No persistent table is changed.
--
-- Required source relations:
--   mimiciv_hosp.diagnoses_icd, mimiciv_hosp.admissions;
--   mimiciv_derived.icustay_detail, mimiciv_derived.age, mimiciv_derived.bg,
--   mimiciv_derived.sapsii, mimiciv_derived.oasis,
--   mimiciv_derived.first_day_sofa.
-- These derived concepts must already exist. The historical generation
-- version of the derived tables is not pinned in the supplied script.
-- Document the actual local concept versions before reproducing the analysis.
-- Public reference implementations (MIT-LCP mimic-code; not a version pin):
-- https://github.com/MIT-LCP/mimic-code/blob/main/mimic-iv/concepts_postgres/score/sapsii.sql
-- https://github.com/MIT-LCP/mimic-code/blob/main/mimic-iv/concepts_postgres/score/oasis.sql
-- https://github.com/MIT-LCP/mimic-code/blob/main/mimic-iv/concepts_postgres/firstday/first_day_sofa.sql
--
-- Cohort: the original common 24-hour landmark risk set. Steps 1-5 retain
-- the executable cohort construction used in module 01. Each score table
-- is LEFT JOINed by stay_id; missing scores must not exclude patients.
-- A unique index rejects duplicated output stays. Source-row and identifier
-- match flags are retained for downstream QC.
--
-- Purpose: Supplementary Table S10 and the severity-score comparisons.
-- SAPS II is the primary conventional benchmark, OASIS the additional
-- benchmark, and full six-component SOFA the supplementary benchmark.
-- Extract the existing nominal first-day derived scores exactly as stored.
-- Do not recalculate scores, substitute missing points, or change upstream
-- scoring rules in this SQL. Missing component points can contribute zero
-- to stored totals under the upstream scoring conventions; preserve NULL
-- component points for QC. A nonmissing point (including zero) does not
-- establish raw clinical measurement availability or completeness.
-- Some upstream concepts may include pre-ICU measurements. The final score
-- tables alone cannot verify the timestamps of all constituent measurements
-- or their real-time availability. SAPS II start/end times are preserved for
-- nominal window QC, not as proof of a strict real-time 24-hour score.
--
-- R3 fits a separate logistic score-to-risk mapping in MIMIC-IV for each
-- total score and the study endpoint (28-day post-landmark in-hospital
-- mortality), then applies that mapping unchanged in eICU-CRD. These are
-- retrospective reference benchmarks, not prospectively available 12-hour
-- or verified real-time 24-hour scores. The original SAPS II and OASIS
-- probabilities are retained for QC only, not used as study-endpoint risks.
-- No original SOFA probability is extracted.
--
-- Output: one row per landmark stay, 60 columns. Export ALL rows of the
-- final SELECT to MIMIC-B.xlsx, preserving column names, ordering and NULL
-- component points, for the current R0 input contract. A CSV export requires
-- an appropriate import or conversion step before using the current R0.
-- R0 checks the cohort identifiers and prefixes new fields with b__.
-- R3 uses b__sapsii, b__oasis and b__sofa as benchmark totals.
--
-- Study-snapshot QC targets (not new eligibility criteria):
--   1,009 unique stays; exact identifier set matches module 01.
--   All three source rows, total scores and identifier matches: 1,009 each.
--   All 1,009 SAPS II nominal windows match ICU admission to +24 hours.
--   SAPS II: median (IQR) 41 (34-51); all 15 points present: 329 (32.6%).
--   OASIS:   median (IQR) 35 (29-41); all 10 points present: 951 (94.3%).
--   SOFA:    median (IQR)  6 (4-9);  all  6 points present: 472 (46.8%).
-- R3 checks integer totals, theoretical ranges, component point values and
-- sums of available component points; these are not checks of raw clinical
-- measurement completeness. Investigate discrepancies rather than changing
-- source scores or discarding patients to force agreement.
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

DROP TABLE IF EXISTS pg_temp.tmp_l24_severity_scores;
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
-- STEP 6. Extract first-day conventional severity benchmarks
--
-- Primary conventional benchmark: SAPS II. Additional benchmark: OASIS.
-- Supplementary benchmark: full first-day SOFA.
-- The source score columns are retained unchanged; prefixes identify
-- the score family and prevent duplicate column names in the export.
-- =========================================================

CREATE TEMP TABLE tmp_l24_severity_scores
ON COMMIT PRESERVE ROWS AS

SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,
    c.icu_intime,
    c.landmark_time,

    -- SAPS II: total, original probability, nominal score window,
    -- and all 15 component scores available in the source table.
    CASE WHEN s.stay_id IS NOT NULL THEN 1 ELSE 0 END
        AS sapsii_row_present,
    CASE
        WHEN s.stay_id IS NULL THEN NULL
        WHEN s.subject_id = c.subject_id AND s.hadm_id = c.hadm_id
            THEN 1
        ELSE 0
    END AS sapsii_id_match,
    s.sapsii,
    s.sapsii_prob,
    s.starttime AS sapsii_starttime,
    s.endtime AS sapsii_endtime,
    CASE
        WHEN s.starttime IS NULL OR s.endtime IS NULL THEN NULL
        WHEN s.starttime = c.icu_intime
            AND s.endtime = c.landmark_time THEN 1
        ELSE 0
    END AS sapsii_window_match,
    s.age_score AS sapsii_age_score,
    s.hr_score AS sapsii_hr_score,
    s.sysbp_score AS sapsii_sysbp_score,
    s.temp_score AS sapsii_temp_score,
    s.pao2fio2_score AS sapsii_pao2fio2_score,
    s.uo_score AS sapsii_uo_score,
    s.bun_score AS sapsii_bun_score,
    s.wbc_score AS sapsii_wbc_score,
    s.potassium_score AS sapsii_potassium_score,
    s.sodium_score AS sapsii_sodium_score,
    s.bicarbonate_score AS sapsii_bicarbonate_score,
    s.bilirubin_score AS sapsii_bilirubin_score,
    s.gcs_score AS sapsii_gcs_score,
    s.comorbidity_score AS sapsii_comorbidity_score,
    s.admissiontype_score AS sapsii_admissiontype_score,

    -- Full first-day SOFA, including the renal component.
    -- Use first_day_sofa rather than the rolling hourly sofa table.
    CASE WHEN f.stay_id IS NOT NULL THEN 1 ELSE 0 END
        AS sofa_row_present,
    CASE
        WHEN f.stay_id IS NULL THEN NULL
        WHEN f.subject_id = c.subject_id AND f.hadm_id = c.hadm_id
            THEN 1
        ELSE 0
    END AS sofa_id_match,
    f.sofa,
    f.respiration AS sofa_respiration,
    f.coagulation AS sofa_coagulation,
    f.liver AS sofa_liver,
    f.cardiovascular AS sofa_cardiovascular,
    f.cns AS sofa_cns,
    f.renal AS sofa_renal,

    -- OASIS: total, original probability, and all available
    -- component input summaries and scores from the source table.
    CASE WHEN o.stay_id IS NOT NULL THEN 1 ELSE 0 END
        AS oasis_row_present,
    CASE
        WHEN o.stay_id IS NULL THEN NULL
        WHEN o.subject_id = c.subject_id AND o.hadm_id = c.hadm_id
            THEN 1
        ELSE 0
    END AS oasis_id_match,
    o.oasis,
    o.oasis_prob,
    o.age AS oasis_age,
    o.age_score AS oasis_age_score,
    o.preiculos AS oasis_preiculos,
    o.preiculos_score AS oasis_preiculos_score,
    o.gcs AS oasis_gcs,
    o.gcs_score AS oasis_gcs_score,
    o.heartrate AS oasis_heartrate,
    o.heart_rate_score AS oasis_heart_rate_score,
    o.meanbp AS oasis_meanbp,
    o.mbp_score AS oasis_mbp_score,
    o.resprate AS oasis_resprate,
    o.resp_rate_score AS oasis_resp_rate_score,
    o.temp AS oasis_temp,
    o.temp_score AS oasis_temp_score,
    o.urineoutput AS oasis_urineoutput,
    o.urineoutput_score AS oasis_urineoutput_score,
    o.mechvent AS oasis_mechvent,
    o.mechvent_score AS oasis_mechvent_score,
    o.electivesurgery AS oasis_electivesurgery,
    o.electivesurgery_score AS oasis_electivesurgery_score

FROM tmp_l24_cohort AS c

LEFT JOIN mimiciv_derived.sapsii AS s
    ON s.stay_id = c.stay_id

LEFT JOIN mimiciv_derived.first_day_sofa AS f
    ON f.stay_id = c.stay_id

LEFT JOIN mimiciv_derived.oasis AS o
    ON o.stay_id = c.stay_id;

-- Guard against one-to-many source joins. If this index cannot be
-- created, investigate duplicated score rows; do not arbitrarily
-- select one score using DISTINCT ON or silently discard patients.
CREATE UNIQUE INDEX tmp_l24_severity_scores_stay_idx
    ON tmp_l24_severity_scores (stay_id);

-- =========================================================
-- STEP 7. Export one row per original landmark stay
-- QC: verify 1009 rows, unique IDs, exact original ID set,
-- all present-score ID matches, nominal SAPS II window match,
-- score coverage, plausible values and component consistency.
-- NULL values are deliberately preserved.
-- =========================================================

SELECT *
FROM tmp_l24_severity_scores
ORDER BY subject_id, stay_id;
