-- ============================================================================
-- 03 | MIMIC-IV: Glasgow Coma Scale (GCS) extraction
-- Database: MIMIC-IV v3.1 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original MIMIC-03.txt (arterial-only Version 2).
-- The original cohort, GCS derivation and output schema are retained.
-- Cleanup statements are scoped to the session's temporary schema.
-- This script is standalone: execute the entire file in ONE database session.
-- It reconstructs the common 24-hour landmark cohort independently of 01/02.
--
-- Required source relations:
--   mimiciv_hosp.diagnoses_icd, mimiciv_hosp.admissions,
--   mimiciv_derived.icustay_detail, mimiciv_derived.age, mimiciv_derived.bg,
--   mimiciv_icu.chartevents
-- The historical generation version of the derived concepts is not recorded
-- in the supplied script; document the local version when rerunning.
--
-- Output: one row per selected 24-hour landmark ICU stay (9 columns).
-- Suggested local export: MIMIC-03.csv or MIMIC-03.xlsx (all rows).
-- Merge with module 01 by stay_id after checking uniqueness, identical stay
-- sets, and matching subject_id and hadm_id. Preserve NULL GCS values and the
-- selected chart times. Reconcile repeated identifier and QC fields explicitly.
-- The R0 input uses gcs_last_12h and gcs_last_24h; retain their names and values.
--
-- Study-snapshot reference counts (validation targets, not enforced filters):
--   Unique stays/patients = 1009.
--   Observed GCS at 12 h = 1003; missing = 6.
--   Observed GCS at 24 h = 1006; missing = 3.
--   Complete GCS totals should lie within 3-15; the latest selected chart time
--   must not exceed its information cutoff. Verify values and times against
--   the original extract and the corresponding fields in modules 10 and 11.
--
-- GCS uses the maximum valid numeric value of each component when multiple
-- records occur at the same stay_id and charttime, then sums complete E/V/M.
-- A recorded verbal value of 1 is retained, including intubation-related
-- values; this script does not assign a default value or parse text labels.
-- The intubation-label and source-record audit is in module 10 (MIMIC-D);
-- sedative-infusion evidence and further source QC are in module 11 (MIMIC-E).
-- Neither module redefines the primary GCS predictors.
--
-- Timing is based on retrospective charttime, not storetime. A charttime at
-- or before the cutoff does not establish that the record was entered or
-- available to clinicians by that cutoff. Sedation and airway management may
-- influence the recorded score; missing values are not assumed normal.
--
-- Data governance: the final query returns credentialed patient-level records.
-- Keep all exports, patient identifiers and intermediate data local. Share
-- only the extraction code, not patient-level outputs.
-- ============================================================================

-- =========================================================
-- MIMIC-IV COPD with hypercapnic acidosis
-- GCS extraction for the common 24-hour landmark cohort
-- Version 2: strict documented arterial specimens for cohort eligibility
--            (mimiciv_derived.bg.specimen = 'ART.').
--
-- Primary comparison:
--   gcs_last_12h
--       Last complete valid GCS available from ICU admission
--       through ICU admission +12 hours.
--
--   gcs_last_24h
--       Last complete valid GCS available from ICU admission
--       through ICU admission +24 hours.
--
-- Common cohort:
--   Patients must remain alive, hospitalized, and in the ICU
--   at ICU admission +24 hours.
--
-- GCS definition:
--   Eye Opening      itemid = 220739, valid range 1-4
--   Verbal Response  itemid = 223900, valid range 1-5
--   Motor Response   itemid = 223901, valid range 1-6
--
-- A complete GCS is calculated only when all three components
-- are present at the same charttime and all values are valid.
--
-- Safeguards:
--   - No imputation of missing GCS components or assumed normal scores.
--   - The last complete observed GCS may precede the cutoff; this is
--     a latest-available-value rule, not a GCS measured exactly at cutoff.
--   - No default score for intubated or sedated patients.
--   - gcs_last_12h uses only records at or before ICU +12 h.
--   - Records with charttime after +12 h are excluded from gcs_last_12h.
--     Record entry time is not assessed by this extraction.
--
-- Final output:
--   subject_id
--   stay_id
--   hadm_id
--   landmark_hour = 24
--   gcs_last_12h
--   gcs_last_24h
--   gcs_last_time_12h
--   gcs_last_time_24h
--   cohort_n_qc
-- =========================================================


-- Optional session settings
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';


-- =========================================================
-- STEP 0. Remove only this module's session-local temporary tables
-- =========================================================

DROP TABLE IF EXISTS pg_temp.tmp_gcs24_final;
DROP TABLE IF EXISTS pg_temp.tmp_gcs24_complete;
DROP TABLE IF EXISTS pg_temp.tmp_gcs24_events;
DROP TABLE IF EXISTS pg_temp.tmp_gcs24_cohort;
DROP TABLE IF EXISTS pg_temp.tmp_gcs24_baseline;
DROP TABLE IF EXISTS pg_temp.tmp_gcs24_bg;
DROP TABLE IF EXISTS pg_temp.tmp_gcs24_basic;
DROP TABLE IF EXISTS pg_temp.tmp_gcs24_copd_hadm;


-- =========================================================
-- STEP 1. COPD-related hospital admissions
-- =========================================================

CREATE TEMP TABLE tmp_gcs24_copd_hadm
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

CREATE INDEX tmp_gcs24_copd_hadm_idx
    ON tmp_gcs24_copd_hadm (hadm_id);

ANALYZE tmp_gcs24_copd_hadm;


-- =========================================================
-- STEP 2. First ICU stay from the earliest eligible
-- COPD-related hospitalization for each patient
-- =========================================================

CREATE TEMP TABLE tmp_gcs24_basic
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (icu.subject_id)
    icu.subject_id,
    icu.stay_id,
    icu.hadm_id,
    icu.icu_intime,
    icu.icu_outtime,
    icu.admittime
FROM mimiciv_derived.icustay_detail AS icu
INNER JOIN mimiciv_derived.age AS age
    ON age.hadm_id = icu.hadm_id
INNER JOIN tmp_gcs24_copd_hadm AS copd
    ON copd.hadm_id = icu.hadm_id
WHERE icu.first_icu_stay = TRUE
  AND age.age BETWEEN 18 AND 120
ORDER BY
    icu.subject_id,
    icu.icu_intime ASC,
    icu.stay_id ASC;

CREATE UNIQUE INDEX tmp_gcs24_basic_stay_idx
    ON tmp_gcs24_basic (stay_id);

CREATE INDEX tmp_gcs24_basic_hadm_idx
    ON tmp_gcs24_basic (hadm_id);

CREATE INDEX tmp_gcs24_basic_subject_hadm_idx
    ON tmp_gcs24_basic (subject_id, hadm_id);

ANALYZE tmp_gcs24_basic;


-- =========================================================
-- STEP 3. Extract complete paired blood gases in the
-- baseline window: ICU -12 hours to ICU +6 hours
--
-- Only explicitly documented arterial specimens (specimen = 'ART.')
-- are eligible, matching modules 01 and 02.
-- Select the closest complete arterial record first, then apply
-- pH < 7.35 and PaCO2 > 45 mmHg in STEP 4.
-- =========================================================

CREATE TEMP TABLE tmp_gcs24_bg
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    b.icu_intime,
    b.icu_outtime,
    b.admittime,
    bg.charttime,
    bg.ph,
    bg.pco2
FROM tmp_gcs24_basic AS b
INNER JOIN mimiciv_derived.bg AS bg
    ON bg.subject_id = b.subject_id
   AND bg.hadm_id = b.hadm_id
   AND bg.charttime BETWEEN
       b.icu_intime - INTERVAL '12 hour'
       AND b.icu_intime + INTERVAL '6 hour'
WHERE bg.ph IS NOT NULL
  AND bg.pco2 IS NOT NULL
  AND bg.specimen = 'ART.';  -- strict arterial specimens only

CREATE INDEX tmp_gcs24_bg_stay_time_idx
    ON tmp_gcs24_bg (stay_id, charttime);

ANALYZE tmp_gcs24_bg;


-- =========================================================
-- STEP 4. Select the paired blood gas closest to ICU admission
--
-- Important:
-- Select the closest complete arterial paired blood gas first, then apply:
--   pH < 7.35
--   PaCO2 > 45 mmHg
-- =========================================================

CREATE TEMP TABLE tmp_gcs24_baseline
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (stay_id)
    subject_id,
    stay_id,
    hadm_id,
    icu_intime,
    icu_outtime,
    admittime,
    charttime AS baseline_bg_time,
    ph AS baseline_ph,
    pco2 AS baseline_pco2
FROM tmp_gcs24_bg
ORDER BY
    stay_id,
    ABS(EXTRACT(EPOCH FROM (charttime - icu_intime))) ASC,
    charttime ASC;

DELETE FROM tmp_gcs24_baseline
WHERE baseline_ph >= 7.35
   OR baseline_pco2 <= 45;

CREATE UNIQUE INDEX tmp_gcs24_baseline_stay_idx
    ON tmp_gcs24_baseline (stay_id);

CREATE INDEX tmp_gcs24_baseline_hadm_idx
    ON tmp_gcs24_baseline (hadm_id);

ANALYZE tmp_gcs24_baseline;


-- =========================================================
-- STEP 5. Construct the common eligible 24-hour cohort
--
-- At ICU admission +24 hours, the patient must:
--   remain alive
--   remain hospitalized
--   remain in the ICU
-- =========================================================

CREATE TEMP TABLE tmp_gcs24_cohort
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    b.icu_intime,
    24::integer AS landmark_hour,
    b.icu_intime + INTERVAL '12 hour' AS landmark_time_12h,
    b.icu_intime + INTERVAL '24 hour' AS landmark_time_24h
FROM tmp_gcs24_baseline AS b
INNER JOIN mimiciv_hosp.admissions AS a
    ON a.hadm_id = b.hadm_id
WHERE
    (
        a.deathtime IS NULL
        OR a.deathtime > b.icu_intime + INTERVAL '24 hour'
    )
    AND
    (
        a.dischtime IS NULL
        OR a.dischtime > b.icu_intime + INTERVAL '24 hour'
    )
    AND
    (
        b.icu_outtime IS NULL
        OR b.icu_outtime > b.icu_intime + INTERVAL '24 hour'
    );

CREATE UNIQUE INDEX tmp_gcs24_cohort_stay_idx
    ON tmp_gcs24_cohort (stay_id);

ANALYZE tmp_gcs24_cohort;


-- =========================================================
-- STEP 6. Extract only the three GCS component itemids
--
-- Broad extraction window:
--   ICU admission through ICU admission +24 hours
--
-- The 12-hour and 24-hour values are selected separately
-- later from this shared event table.
-- =========================================================

CREATE TEMP TABLE tmp_gcs24_events
ON COMMIT PRESERVE ROWS AS
SELECT
    c.subject_id,
    c.stay_id,
    c.hadm_id,
    ce.charttime,

    MAX(
        CASE
            WHEN ce.itemid = 220739
             AND ce.valuenum BETWEEN 1 AND 4
            THEN ce.valuenum
        END
    ) AS gcs_eye,

    MAX(
        CASE
            WHEN ce.itemid = 223900
             AND ce.valuenum BETWEEN 1 AND 5
            THEN ce.valuenum
        END
    ) AS gcs_verbal,

    MAX(
        CASE
            WHEN ce.itemid = 223901
             AND ce.valuenum BETWEEN 1 AND 6
            THEN ce.valuenum
        END
    ) AS gcs_motor

FROM tmp_gcs24_cohort AS c
INNER JOIN mimiciv_icu.chartevents AS ce
    ON ce.stay_id = c.stay_id
   AND ce.charttime BETWEEN c.icu_intime AND c.landmark_time_24h
   AND ce.itemid IN (220739, 223900, 223901)
   AND ce.valuenum IS NOT NULL
GROUP BY
    c.subject_id,
    c.stay_id,
    c.hadm_id,
    ce.charttime;

CREATE INDEX tmp_gcs24_events_stay_time_idx
    ON tmp_gcs24_events (stay_id, charttime);

ANALYZE tmp_gcs24_events;


-- =========================================================
-- STEP 7. Retain only complete and valid GCS observations
--
-- All three components must be available at exactly the same
-- charttime.
-- =========================================================

CREATE TEMP TABLE tmp_gcs24_complete
ON COMMIT PRESERVE ROWS AS
SELECT
    subject_id,
    stay_id,
    hadm_id,
    charttime,
    (
        gcs_eye
        + gcs_verbal
        + gcs_motor
    )::integer AS gcs_total
FROM tmp_gcs24_events
WHERE gcs_eye IS NOT NULL
  AND gcs_verbal IS NOT NULL
  AND gcs_motor IS NOT NULL;

CREATE INDEX tmp_gcs24_complete_stay_time_idx
    ON tmp_gcs24_complete (stay_id, charttime DESC);

ANALYZE tmp_gcs24_complete;


-- =========================================================
-- STEP 8. Select the last complete GCS by 12 h and by 24 h
--
-- LEFT JOIN LATERAL preserves every eligible patient.
-- Patients without a complete GCS in a window remain NULL.
-- Patients without new GCS observations after +12h can legitimately
-- have the same last complete value at both cutoffs.
-- =========================================================

CREATE TEMP TABLE tmp_gcs24_final
ON COMMIT PRESERVE ROWS AS
SELECT
    c.subject_id,
    c.stay_id,
    c.hadm_id,
    c.landmark_hour,

    g12.gcs_total::integer AS gcs_last_12h,
    g24.gcs_total::integer AS gcs_last_24h,

    -- Timing fields retained for quality control
    g12.charttime AS gcs_last_time_12h,
    g24.charttime AS gcs_last_time_24h,

    COUNT(*) OVER ()::integer AS cohort_n_qc

FROM tmp_gcs24_cohort AS c

LEFT JOIN LATERAL (
    SELECT
        x.gcs_total,
        x.charttime
    FROM tmp_gcs24_complete AS x
    WHERE x.stay_id = c.stay_id
      AND x.charttime >= c.icu_intime
      AND x.charttime <= c.landmark_time_12h
    ORDER BY
        x.charttime DESC
    LIMIT 1
) AS g12
    ON TRUE

LEFT JOIN LATERAL (
    SELECT
        x.gcs_total,
        x.charttime
    FROM tmp_gcs24_complete AS x
    WHERE x.stay_id = c.stay_id
      AND x.charttime >= c.icu_intime
      AND x.charttime <= c.landmark_time_24h
    ORDER BY
        x.charttime DESC
    LIMIT 1
) AS g24
    ON TRUE;

CREATE UNIQUE INDEX tmp_gcs24_final_stay_idx
    ON tmp_gcs24_final (stay_id);

ANALYZE tmp_gcs24_final;


-- =========================================================
-- STEP 9. Final output
-- =========================================================

SELECT
    subject_id,
    stay_id,
    hadm_id,
    landmark_hour,

    gcs_last_12h,
    gcs_last_24h,

    gcs_last_time_12h,
    gcs_last_time_24h,

    cohort_n_qc

FROM tmp_gcs24_final
ORDER BY
    subject_id,
    stay_id;

-- Optional QC (run separately in the same session after the main query).
-- These queries are commented out to preserve the single final result set.
-- SELECT COUNT(*) AS n_rows,
--        COUNT(DISTINCT stay_id) AS n_stays,
--        COUNT(DISTINCT subject_id) AS n_patients,
--        COUNT(gcs_last_12h) AS observed_12h,
--        COUNT(*) - COUNT(gcs_last_12h) AS missing_12h,
--        COUNT(gcs_last_24h) AS observed_24h,
--        COUNT(*) - COUNT(gcs_last_24h) AS missing_24h,
--        COUNT(*) FILTER (WHERE gcs_last_12h NOT BETWEEN 3 AND 15
--                          OR gcs_last_24h NOT BETWEEN 3 AND 15) AS invalid_gcs,
--        COUNT(*) FILTER (WHERE gcs_last_time_12h IS NOT NULL
--                          AND gcs_last_time_24h IS NULL) AS lost_observation
-- FROM tmp_gcs24_final;
--
-- SELECT COUNT(*) AS invalid_charttime_rows
-- FROM tmp_gcs24_final AS f
-- JOIN tmp_gcs24_cohort AS c USING (stay_id)
-- WHERE f.gcs_last_time_12h < c.icu_intime
--    OR f.gcs_last_time_12h > c.landmark_time_12h
--    OR f.gcs_last_time_24h < c.icu_intime
--    OR f.gcs_last_time_24h > c.landmark_time_24h
--    OR f.gcs_last_time_24h < f.gcs_last_time_12h;
