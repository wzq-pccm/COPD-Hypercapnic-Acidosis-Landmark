-- ============================================================================
-- 05 | MIMIC-IV: Demographic and supplementary descriptive data
-- Database: MIMIC-IV v3.1 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original MIMIC-05.txt (demographic source fields), with cohort
-- selection aligned to module 01. Steps 1-5 reproduce the executable cohort
-- construction in module 01, using module-specific temporary table names.
-- Unlike the historical broad adult ICU lookup, this version is restricted to
-- the study's common 24-hour landmark cohort. The original lookup selected
-- DISTINCT ON (subject_id) without a deterministic ordering or COPD criteria.
--
-- Required source relations:
--   mimiciv_hosp.diagnoses_icd, mimiciv_hosp.admissions,
--   mimiciv_derived.icustay_detail, mimiciv_derived.age, mimiciv_derived.bg,
--   mimiciv_derived.first_day_weight, mimiciv_derived.first_day_height.
-- Use the derived-concept versions corresponding to the study data snapshot.
--
-- Execution: run this entire standalone script in one PostgreSQL session.
-- Stop on errors. No permanent database tables are created or modified.
-- Output: one row per selected landmark ICU stay, with the original 11
-- demographic output columns. Suggested local export: MIMIC-05.csv or
-- MIMIC-05.xlsx (all rows).
--
-- The integrated MIMIC-IV landmark input for R0 requires the raw race field
-- from this module for descriptive race/ethnicity summaries. Race is not a
-- predictor in the primary models. Use age and gender from module 01 for
-- analysis; the rounded age and remaining auxiliary fields in this output
-- are retained for compatibility with the historical demographic query.
-- Merge only race by stay_id after verifying subject_id and hadm_id, unique
-- keys and equality of the landmark stay sets. Retain all module 01 rows.
-- Do not fill missing race with a value from a different admission.
--
-- This is a cohort-aligned revision of the historical demographic extraction,
-- not a verified reproduction of the historical manual linkage procedure.
-- Before adopting the output, compare raw race values and missingness at the
-- individual-stay level with the original integrated landmark input.
-- Reference checks for the study snapshot (not enforced filters): 1009 unique
-- stays/patients; after the original R grouping, Asian 13, Black 41,
-- Hispanic/Latino 20, White 566, Other/Unknown 369. Aggregate agreement alone
-- does not establish row-level equality. Investigate discrepancies rather
-- than changing values to match published counts.
--
-- Data governance: patient-level exports and identifiers must remain local.
-- Publish only the extraction code, not credentialed patient-level outputs.
-- ============================================================================

-- Optional session settings
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';

-- =========================================================
-- STEP 0. Remove only this module's session-local temporary tables
-- =========================================================

DROP TABLE IF EXISTS pg_temp.tmp_demo24_final;
DROP TABLE IF EXISTS pg_temp.tmp_demo24_cohort;
DROP TABLE IF EXISTS pg_temp.tmp_demo24_eligibility_bg;
DROP TABLE IF EXISTS pg_temp.tmp_demo24_bg_events;
DROP TABLE IF EXISTS pg_temp.tmp_demo24_basic;
DROP TABLE IF EXISTS pg_temp.tmp_demo24_copd_hadm;


-- =========================================================
-- STEP 1. Identify COPD-related hospital admissions
-- =========================================================

CREATE TEMP TABLE tmp_demo24_copd_hadm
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

CREATE UNIQUE INDEX tmp_demo24_copd_hadm_idx
    ON tmp_demo24_copd_hadm (hadm_id);

ANALYZE tmp_demo24_copd_hadm;


-- =========================================================
-- STEP 2. Select the first eligible ICU stay from the earliest
-- COPD-related hospitalization for each patient
-- =========================================================

CREATE TEMP TABLE tmp_demo24_basic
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

INNER JOIN tmp_demo24_copd_hadm AS copd
    ON copd.hadm_id = icu.hadm_id

WHERE icu.first_icu_stay = TRUE
  AND age.age BETWEEN 18 AND 120

ORDER BY
    icu.subject_id,
    icu.icu_intime ASC,
    icu.stay_id ASC;

CREATE UNIQUE INDEX tmp_demo24_basic_stay_idx
    ON tmp_demo24_basic (stay_id);

CREATE INDEX tmp_demo24_basic_subject_hadm_idx
    ON tmp_demo24_basic (subject_id, hadm_id);

CREATE INDEX tmp_demo24_basic_hadm_idx
    ON tmp_demo24_basic (hadm_id);

ANALYZE tmp_demo24_basic;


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

CREATE TEMP TABLE tmp_demo24_bg_events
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

FROM tmp_demo24_basic AS b

INNER JOIN mimiciv_derived.bg AS bg
    ON bg.subject_id = b.subject_id
   AND bg.hadm_id = b.hadm_id
   AND bg.charttime BETWEEN
       b.icu_intime - INTERVAL '12 hour'
       AND b.icu_intime + INTERVAL '24 hour'

WHERE bg.ph IS NOT NULL
  AND bg.pco2 IS NOT NULL
  AND bg.specimen = 'ART.';  -- strict documented arterial specimens only

CREATE INDEX tmp_demo24_bg_events_stay_time_idx
    ON tmp_demo24_bg_events (stay_id, charttime);

ANALYZE tmp_demo24_bg_events;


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

CREATE TEMP TABLE tmp_demo24_eligibility_bg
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

FROM tmp_demo24_bg_events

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
DELETE FROM tmp_demo24_eligibility_bg

WHERE eligibility_ph >= 7.35
   OR eligibility_pco2 <= 45;

CREATE UNIQUE INDEX tmp_demo24_eligibility_bg_stay_idx
    ON tmp_demo24_eligibility_bg (stay_id);

CREATE INDEX tmp_demo24_eligibility_bg_hadm_idx
    ON tmp_demo24_eligibility_bg (hadm_id);

ANALYZE tmp_demo24_eligibility_bg;


-- =========================================================
-- STEP 5. Construct the eligible 24-hour landmark cohort
--
-- At ICU admission +24 hours, the patient must:
--   remain alive, remain hospitalized, and remain in the ICU.
-- =========================================================

CREATE TEMP TABLE tmp_demo24_cohort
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

FROM tmp_demo24_eligibility_bg AS b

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

CREATE UNIQUE INDEX tmp_demo24_cohort_stay_idx
    ON tmp_demo24_cohort (stay_id);

CREATE INDEX tmp_demo24_cohort_hadm_idx
    ON tmp_demo24_cohort (hadm_id);

CREATE INDEX tmp_demo24_cohort_subject_hadm_idx
    ON tmp_demo24_cohort (subject_id, hadm_id);

ANALYZE tmp_demo24_cohort;


-- =========================================================
-- STEP 6. Retrieve demographics for the selected landmark stays
-- =========================================================
-- Race and administrative fields are linked to the selected admission/stay.
-- Left joins retain the cohort even if a descriptive field is unavailable.
-- Age and gender are drawn from the same cohort construction as module 01;
-- age is rounded here only to retain the historical output format.
-- The first-day weight and height fields are auxiliary descriptive data,
-- not predictors used in either of the primary models.
-- DISTINCT removes identical full rows only. Unique indexes below guard
-- against conflicting source rows instead of selecting one arbitrarily.

CREATE TEMP TABLE tmp_demo24_final
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT
    c.subject_id,
    c.stay_id,
    c.hadm_id,
    ROUND(c.age::numeric, 0) AS age,
    c.gender,
    icu.race,
    weight.weight,
    height.height,
    adm.insurance,
    adm.language,
    adm.marital_status
FROM tmp_demo24_cohort AS c
LEFT JOIN mimiciv_derived.icustay_detail AS icu
    ON icu.stay_id = c.stay_id
   AND icu.subject_id = c.subject_id
   AND icu.hadm_id = c.hadm_id
LEFT JOIN mimiciv_derived.first_day_weight AS weight
    ON weight.stay_id = c.stay_id
LEFT JOIN mimiciv_derived.first_day_height AS height
    ON height.stay_id = c.stay_id
LEFT JOIN mimiciv_hosp.admissions AS adm
    ON adm.hadm_id = c.hadm_id
   AND adm.subject_id = c.subject_id;

CREATE UNIQUE INDEX tmp_demo24_final_stay_idx
    ON tmp_demo24_final (stay_id);

CREATE UNIQUE INDEX tmp_demo24_final_subject_idx
    ON tmp_demo24_final (subject_id);

ANALYZE tmp_demo24_final;


-- =========================================================
-- STEP 7. Final output (original demographic column names and order)
-- =========================================================

SELECT
    subject_id,
    stay_id,
    hadm_id,
    age,
    gender,
    race,
    weight,
    height,
    insurance,
    language,
    marital_status
FROM tmp_demo24_final
ORDER BY subject_id, stay_id;

-- =========================================================
-- Optional QC (run separately in the same session after the main query)
-- =========================================================
-- SELECT (SELECT COUNT(*) FROM tmp_demo24_cohort) AS cohort_n,
--        COUNT(*) AS output_n,
--        COUNT(DISTINCT stay_id) AS unique_stays,
--        COUNT(DISTINCT subject_id) AS unique_patients,
--        COUNT(*) FILTER (WHERE race IS NULL) AS missing_race
-- FROM tmp_demo24_final;
--
-- Verify that all three identifiers match the output of module 01 after
-- exporting and joining locally. If module 01 was also executed in the same
-- session, the following optional query compares the actual stay sets:
-- SELECT COUNT(*) AS mismatched_keys
-- FROM (
--     (SELECT subject_id, hadm_id, stay_id FROM pg_temp.tmp_l24_final
--      EXCEPT
--      SELECT subject_id, hadm_id, stay_id FROM pg_temp.tmp_demo24_final)
--     UNION ALL
--     (SELECT subject_id, hadm_id, stay_id FROM pg_temp.tmp_demo24_final
--      EXCEPT
--      SELECT subject_id, hadm_id, stay_id FROM pg_temp.tmp_l24_final)
-- ) AS differences;
-- Expected mismatched_keys: 0. Do not publish any patient-level QC output.
