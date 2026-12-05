-- ============================================================================
-- 01 | MIMIC-IV: Primary landmark cohort and paired predictor extraction
-- Database: MIMIC-IV v3.1 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original MIMIC-01.txt (arterial-only Version 3).
-- The study's original executable extraction and output schema are retained.
-- Cleanup statements are explicitly scoped to the session's temporary schema.
-- This script is standalone: execute the entire file in ONE database session.
--
-- Required source schemas and relations:
--   mimiciv_hosp.diagnoses_icd, mimiciv_hosp.admissions
--   mimiciv_derived.icustay_detail, mimiciv_derived.age, mimiciv_derived.bg,
--   mimiciv_derived.vitalsign, mimiciv_derived.chemistry
-- These derived relations must already exist in the local MIMIC-IV database.
-- The historical generation version of the derived concepts is not recorded
-- in the supplied extraction script; document the local version when rerunning.
--
-- Output: one row per selected 24-hour landmark ICU stay (67 columns).
-- Suggested local export: MIMIC-01.csv (or MIMIC-01.xlsx, without a row limit).
-- Expected on the study snapshot: 1,009 unique stays/patients and 201 primary
-- outcome events. The pre-blood-gas index cohort contained 9,111 stays.
-- These are validation targets, not instructions to force counts or drop rows.
-- Compare the identifiers and values against the original export before merging.
-- GCS, IMV, race and CCI are obtained in separate companion modules; this export
-- alone is not the full original modeling input workbook consumed by R0.
-- The 28-day post-landmark in-hospital death indicator is the primary outcome;
-- other outcomes and audit fields are retained for reproducibility.
--
-- Timing uses retrospective recorded chart times and derived concepts, not a
-- verified audit of real-time availability of every measurement. The original
-- ordering and tie rules are preserved; exact same-time duplicate blood-gas
-- rows with conflicting values are not resolved by an additional tie-breaker.
-- Investigate such discrepancies on rerun rather than silently changing rules.
--
-- Data governance: the final query returns credentialed patient-level records.
-- Keep all exports, patient identifiers and intermediate data local. Do not
-- commit these data to a public repository. Only the extraction code is shared.
-- ============================================================================

-- =========================================================
-- MIMIC-IV COPD with documented early hypercapnic acidosis
-- Revised paired extraction for M12-L24 and M24-L24
-- Version 3: restrict eligibility and predictor blood gases to
--            explicitly documented arterial specimens (specimen = 'ART.').
--            Retains Version 2's M24 HR/SpO2 (12, 24] h window.
--
-- Model notation:
--   M12-L24 = the model using information available through
--              ICU admission +12 hours, fitted/evaluated in the
--              24-hour landmark risk set.
--   M24-L24 = the model using information available through
--              ICU admission +24 hours, fitted/evaluated in the
--              same 24-hour landmark risk set.
--
-- Eligibility-defining paired blood-gas window:
--   ICU admission -12 hours to ICU admission +6 hours
--
-- Eligibility-defining paired blood-gas selection:
--   1. pH and PaCO2 must come from the same arterial record
--      (mimiciv_derived.bg.specimen = 'ART.').
--   2. Select the complete arterial paired record closest to ICU admission.
--   3. If two records are equally distant, select the earlier record.
--   4. Apply pH < 7.35 and PaCO2 > 45 mmHg only after selection.
--
-- Predictor rules implemented in this script:
--   * Age and sex: fixed at ICU admission.
--   * pH and PaCO2: most recent complete ARTERIAL paired blood-gas
--     record available by the model-specific information cutoff.
--     Venous/mixed/central-venous/unknown specimens are excluded.
--   * Heart rate:
--       M12-L24: median during the information interval (6, 12] hours.
--       M24-L24: median during the update interval (12, 24] hours.
--   * Respiratory rate: latest valid value from ICU admission through
--     the model-specific information cutoff.
--   * SpO2:
--       M12-L24: median during the information interval (6, 12] hours.
--       M24-L24: median during the update interval (12, 24] hours.
--   * BUN: latest nonmissing value within ICU -6 hours through the
--     model-specific information cutoff.
--
-- Blood-gas measurement-process variables:
--   * number of complete paired records by +12 and +24 hours;
--   * number/availability of new paired records during (12, 24] hours;
--   * elapsed time from the latest paired record to each cutoff;
--   * whether the +24-hour blood gas was carried forward from +12 hours;
--   * pH and PaCO2 changes from the +12-hour information state.
--
-- Variables intentionally excluded from this script:
--   * GCS (to be extracted and merged using a separate script)
--   * IMV (to be extracted and merged using a separate script)
--   * NIV
--   * Vasopressor use
--   * Hemoglobin
--   * WBC
--   * Urine output
--
-- Landmark:
--   ICU admission +24 hours
--
-- At the landmark, the patient must:
--   1. remain alive;
--   2. remain hospitalized;
--   3. remain in the ICU.
--
-- Outcomes retained for current and possible future analyses:
--   * 7-day post-landmark in-hospital mortality;
--   * 28-day post-landmark in-hospital mortality;
--   * overall in-hospital mortality;
--   * alive hospital discharge within 7 days after the landmark.
-- =========================================================


-- Optional session settings
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';


-- =========================================================
-- STEP 0. Remove only this session's temporary tables from an earlier run
-- =========================================================

DROP TABLE IF EXISTS pg_temp.tmp_l24_final;
DROP TABLE IF EXISTS pg_temp.tmp_l24_bun_24h;
DROP TABLE IF EXISTS pg_temp.tmp_l24_bun_12h;
DROP TABLE IF EXISTS pg_temp.tmp_l24_chemistry_events;
DROP TABLE IF EXISTS pg_temp.tmp_l24_rr_last_24h;
DROP TABLE IF EXISTS pg_temp.tmp_l24_rr_last_12h;
DROP TABLE IF EXISTS pg_temp.tmp_l24_vitals;
DROP TABLE IF EXISTS pg_temp.tmp_l24_vital_events_m24_recent;
DROP TABLE IF EXISTS pg_temp.tmp_l24_vital_events_m12_recent;
DROP TABLE IF EXISTS pg_temp.tmp_l24_vital_events_all;
DROP TABLE IF EXISTS pg_temp.tmp_l24_bg_summary;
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
-- Optional cohort check
-- =========================================================

-- SELECT
--     COUNT(*) AS total_rows,
--     COUNT(DISTINCT stay_id) AS unique_stays
-- FROM tmp_l24_cohort;


-- =========================================================
-- STEP 6. Select paired blood-gas information states at +12
-- and +24 hours and derive measurement-process variables
--
-- M12-L24 predictor:
--   most recent complete paired blood gas available by +12 hours.
--
-- M24-L24 predictor:
--   most recent complete paired blood gas available by +24 hours.
--
-- Update interval:
--   (ICU +12 hours, ICU +24 hours].
-- =========================================================

CREATE TEMP TABLE tmp_l24_bg_summary
ON COMMIT PRESERVE ROWS AS

WITH bg_ranked AS (

    SELECT
        c.subject_id,
        c.stay_id,
        c.hadm_id,
        c.icu_intime,
        c.earlier_information_cutoff_time,
        c.later_information_cutoff_time,
        c.eligibility_bg_time,

        bg.charttime,
        bg.ph,
        bg.pco2,

        ROW_NUMBER() OVER (
            PARTITION BY c.stay_id
            ORDER BY bg.charttime DESC
        ) AS rn_by_24h,

        COUNT(*) OVER (
            PARTITION BY c.stay_id
        ) AS paired_bg_n_by_24h,

        COUNT(*) FILTER (
            WHERE bg.charttime <= c.earlier_information_cutoff_time
        ) OVER (
            PARTITION BY c.stay_id
        ) AS paired_bg_n_by_12h,

        COUNT(*) FILTER (
            WHERE bg.charttime > c.earlier_information_cutoff_time
              AND bg.charttime <= c.later_information_cutoff_time
        ) OVER (
            PARTITION BY c.stay_id
        ) AS new_paired_bg_n_12_24h,

        MAX(
            CASE
                WHEN bg.charttime >= c.icu_intime
                 AND bg.charttime <= c.earlier_information_cutoff_time
                THEN 1
                ELSE 0
            END
        ) OVER (
            PARTITION BY c.stay_id
        ) AS any_post_icu_paired_bg_by_12h,

        MAX(
            CASE
                WHEN bg.charttime >= c.icu_intime THEN 1
                ELSE 0
            END
        ) OVER (
            PARTITION BY c.stay_id
        ) AS any_post_icu_paired_bg_by_24h

    FROM tmp_l24_cohort AS c

    INNER JOIN tmp_l24_bg_events AS bg
        ON bg.stay_id = c.stay_id
       AND bg.charttime <= c.later_information_cutoff_time
),

m24_latest AS (

    SELECT
        subject_id,
        stay_id,
        hadm_id,
        icu_intime,
        earlier_information_cutoff_time,
        later_information_cutoff_time,
        eligibility_bg_time,

        charttime AS m24_bg_time,
        ph AS m24_ph,
        pco2 AS m24_pco2,

        paired_bg_n_by_12h,
        paired_bg_n_by_24h,
        new_paired_bg_n_12_24h,
        any_post_icu_paired_bg_by_12h,
        any_post_icu_paired_bg_by_24h

    FROM bg_ranked

    WHERE rn_by_24h = 1
),

m12_latest AS (

    SELECT DISTINCT ON (stay_id)

        subject_id,
        stay_id,
        hadm_id,

        charttime AS m12_bg_time,
        ph AS m12_ph,
        pco2 AS m12_pco2

    FROM bg_ranked

    WHERE charttime <= earlier_information_cutoff_time

    ORDER BY
        stay_id,
        charttime DESC
)

SELECT
    m24.subject_id,
    m24.stay_id,
    m24.hadm_id,

    -- M12-L24 blood-gas predictor
    m12.m12_bg_time,
    m12.m12_ph,
    m12.m12_pco2,

    -- M24-L24 blood-gas predictor
    m24.m24_bg_time,
    m24.m24_ph,
    m24.m24_pco2,

    -- Measurement-process variables by each cutoff
    m24.paired_bg_n_by_12h,
    m24.paired_bg_n_by_24h,
    m24.new_paired_bg_n_12_24h,

    CASE
        WHEN m24.new_paired_bg_n_12_24h > 0 THEN 1
        ELSE 0
    END AS new_paired_bg_available_12_24h,

    EXTRACT(
        EPOCH FROM (
            m24.earlier_information_cutoff_time
            - m12.m12_bg_time
        )
    ) / 3600.0 AS hours_since_latest_paired_bg_at_12h,

    EXTRACT(
        EPOCH FROM (
            m24.later_information_cutoff_time
            - m24.m24_bg_time
        )
    ) / 3600.0 AS hours_since_latest_paired_bg_at_24h,

    m24.any_post_icu_paired_bg_by_12h,
    m24.any_post_icu_paired_bg_by_24h,

    CASE
        WHEN m12.m12_bg_time = m24.eligibility_bg_time THEN 1
        ELSE 0
    END AS m12_bg_same_as_eligibility_bg,

    CASE
        WHEN m24.m24_bg_time = m24.eligibility_bg_time THEN 1
        ELSE 0
    END AS m24_bg_same_as_eligibility_bg,

    CASE
        WHEN m24.new_paired_bg_n_12_24h = 0 THEN 1
        ELSE 0
    END AS m24_bg_carried_forward_from_12h,

    -- Changes in the information state from +12 to +24 hours
    m24.m24_ph - m12.m12_ph
        AS ph_change_12_to_24h,

    m24.m24_pco2 - m12.m12_pco2
        AS pco2_change_12_to_24h

FROM m24_latest AS m24

INNER JOIN m12_latest AS m12
    ON m12.stay_id = m24.stay_id;

CREATE UNIQUE INDEX tmp_l24_bg_summary_stay_idx
    ON tmp_l24_bg_summary (stay_id);

ANALYZE tmp_l24_bg_summary;


-- =========================================================
-- STEP 7. Extract all vital-sign events from ICU admission
-- through +24 hours for latest respiratory-rate values and counts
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
-- STEP 8. Restrict heart-rate and SpO2 summaries to
-- model-specific non-overlapping information windows
--
-- M12-L24 window: (ICU +6 hours, ICU +12 hours]
-- M24-L24 window: (ICU +12 hours, ICU +24 hours]
--
-- Lower bounds are open so the two windows do not overlap at +12 h.
-- =========================================================

CREATE TEMP TABLE tmp_l24_vital_events_m12_recent
ON COMMIT PRESERVE ROWS AS

SELECT
    v.subject_id,
    v.stay_id,
    v.hadm_id,

    v.charttime,
    v.heart_rate,
    v.spo2

FROM tmp_l24_vital_events_all AS v

INNER JOIN tmp_l24_cohort AS c
    ON c.stay_id = v.stay_id

WHERE v.charttime > c.icu_intime + INTERVAL '6 hour'
  AND v.charttime <= c.earlier_information_cutoff_time
  AND (
      v.heart_rate IS NOT NULL
      OR v.spo2 IS NOT NULL
  );

CREATE INDEX tmp_l24_vital_events_m12_recent_stay_time_idx
    ON tmp_l24_vital_events_m12_recent (stay_id, charttime);

ANALYZE tmp_l24_vital_events_m12_recent;


CREATE TEMP TABLE tmp_l24_vital_events_m24_recent
ON COMMIT PRESERVE ROWS AS

SELECT
    v.subject_id,
    v.stay_id,
    v.hadm_id,

    v.charttime,
    v.heart_rate,
    v.spo2

FROM tmp_l24_vital_events_all AS v

INNER JOIN tmp_l24_cohort AS c
    ON c.stay_id = v.stay_id

WHERE v.charttime > c.later_vital_window_start_time
  AND v.charttime <= c.later_information_cutoff_time
  AND (
      v.heart_rate IS NOT NULL
      OR v.spo2 IS NOT NULL
  );

CREATE INDEX tmp_l24_vital_events_m24_recent_stay_time_idx
    ON tmp_l24_vital_events_m24_recent (stay_id, charttime);

ANALYZE tmp_l24_vital_events_m24_recent;


-- =========================================================
-- STEP 9. Calculate M12-L24 and M24-L24 vital-sign variables
--
-- Heart rate and SpO2:
--   medians within their model-specific information windows.
--
-- Respiratory rate:
--   latest valid value from ICU admission through each cutoff.
-- =========================================================

CREATE TEMP TABLE tmp_l24_vitals
ON COMMIT PRESERVE ROWS AS

WITH m12_recent_summary AS (

    SELECT
        subject_id,
        stay_id,
        hadm_id,

        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY heart_rate
        ) FILTER (
            WHERE heart_rate IS NOT NULL
        ) AS m12_hr_median_6_12h,

        COUNT(heart_rate) AS m12_hr_n_6_12h,

        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY spo2
        ) FILTER (
            WHERE spo2 IS NOT NULL
        ) AS m12_spo2_median_6_12h,

        COUNT(spo2) AS m12_spo2_n_6_12h

    FROM tmp_l24_vital_events_m12_recent

    GROUP BY
        subject_id,
        stay_id,
        hadm_id
),

m24_interval_summary AS (

    SELECT
        subject_id,
        stay_id,
        hadm_id,

        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY heart_rate
        ) FILTER (
            WHERE heart_rate IS NOT NULL
        ) AS m24_hr_median_12_24h,

        COUNT(heart_rate) AS m24_hr_n_12_24h,

        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY spo2
        ) FILTER (
            WHERE spo2 IS NOT NULL
        ) AS m24_spo2_median_12_24h,

        COUNT(spo2) AS m24_spo2_n_12_24h

    FROM tmp_l24_vital_events_m24_recent

    GROUP BY
        subject_id,
        stay_id,
        hadm_id
),

rr_counts AS (

    SELECT
        v.subject_id,
        v.stay_id,
        v.hadm_id,

        COUNT(v.resp_rate) FILTER (
            WHERE v.charttime <= c.earlier_information_cutoff_time
        ) AS m12_rr_n_by_12h,

        COUNT(v.resp_rate) AS m24_rr_n_by_24h

    FROM tmp_l24_vital_events_all AS v

    INNER JOIN tmp_l24_cohort AS c
        ON c.stay_id = v.stay_id

    GROUP BY
        v.subject_id,
        v.stay_id,
        v.hadm_id
)

SELECT
    c.subject_id,
    c.stay_id,
    c.hadm_id,

    m12.m12_hr_median_6_12h,
    COALESCE(m12.m12_hr_n_6_12h, 0) AS m12_hr_n_6_12h,

    m12.m12_spo2_median_6_12h,
    COALESCE(m12.m12_spo2_n_6_12h, 0) AS m12_spo2_n_6_12h,

    m24.m24_hr_median_12_24h,
    COALESCE(m24.m24_hr_n_12_24h, 0) AS m24_hr_n_12_24h,

    m24.m24_spo2_median_12_24h,
    COALESCE(m24.m24_spo2_n_12_24h, 0) AS m24_spo2_n_12_24h,

    COALESCE(r.m12_rr_n_by_12h, 0) AS m12_rr_n_by_12h,
    COALESCE(r.m24_rr_n_by_24h, 0) AS m24_rr_n_by_24h

FROM tmp_l24_cohort AS c

LEFT JOIN m12_recent_summary AS m12
    ON m12.stay_id = c.stay_id

LEFT JOIN m24_interval_summary AS m24
    ON m24.stay_id = c.stay_id

LEFT JOIN rr_counts AS r
    ON r.stay_id = c.stay_id;

CREATE UNIQUE INDEX tmp_l24_vitals_stay_idx
    ON tmp_l24_vitals (stay_id);

ANALYZE tmp_l24_vitals;


-- =========================================================
-- STEP 10. Select the latest respiratory-rate value available
-- by +12 hours and by +24 hours
--
-- Tie-breaking:
--   If multiple values share the latest charttime, retain the
--   larger value to make selection deterministic.
-- =========================================================

CREATE TEMP TABLE tmp_l24_rr_last_12h
ON COMMIT PRESERVE ROWS AS

WITH latest_rr AS (

    SELECT DISTINCT ON (v.stay_id)

        v.subject_id,
        v.stay_id,
        v.hadm_id,

        v.resp_rate AS m12_rr_last_by_12h,
        v.charttime AS m12_rr_last_time

    FROM tmp_l24_vital_events_all AS v

    INNER JOIN tmp_l24_cohort AS c
        ON c.stay_id = v.stay_id

    WHERE v.resp_rate IS NOT NULL
      AND v.charttime <= c.earlier_information_cutoff_time

    ORDER BY
        v.stay_id,
        v.charttime DESC,
        v.resp_rate DESC
)

SELECT
    c.subject_id,
    c.stay_id,
    c.hadm_id,

    r.m12_rr_last_by_12h,
    r.m12_rr_last_time

FROM tmp_l24_cohort AS c

LEFT JOIN latest_rr AS r
    ON r.stay_id = c.stay_id;

CREATE UNIQUE INDEX tmp_l24_rr_last_12h_stay_idx
    ON tmp_l24_rr_last_12h (stay_id);

ANALYZE tmp_l24_rr_last_12h;


CREATE TEMP TABLE tmp_l24_rr_last_24h
ON COMMIT PRESERVE ROWS AS

WITH latest_rr AS (

    SELECT DISTINCT ON (stay_id)

        subject_id,
        stay_id,
        hadm_id,

        resp_rate AS m24_rr_last_by_24h,
        charttime AS m24_rr_last_time

    FROM tmp_l24_vital_events_all

    WHERE resp_rate IS NOT NULL

    ORDER BY
        stay_id,
        charttime DESC,
        resp_rate DESC
)

SELECT
    c.subject_id,
    c.stay_id,
    c.hadm_id,

    r.m24_rr_last_by_24h,
    r.m24_rr_last_time

FROM tmp_l24_cohort AS c

LEFT JOIN latest_rr AS r
    ON r.stay_id = c.stay_id;

CREATE UNIQUE INDEX tmp_l24_rr_last_24h_stay_idx
    ON tmp_l24_rr_last_24h (stay_id);

ANALYZE tmp_l24_rr_last_24h;


-- =========================================================
-- STEP 11. Extract BUN events
--
-- Window:
--   ICU admission -6 hours to ICU admission +24 hours
--
-- Each model uses the latest nonmissing BUN available by its
-- own information cutoff.
-- =========================================================

CREATE TEMP TABLE tmp_l24_chemistry_events
ON COMMIT PRESERVE ROWS AS

SELECT
    c.subject_id,
    c.stay_id,
    c.hadm_id,

    chem.charttime,
    chem.bun

FROM tmp_l24_cohort AS c

INNER JOIN mimiciv_derived.chemistry AS chem
    ON chem.subject_id = c.subject_id
   AND chem.hadm_id = c.hadm_id
   AND chem.charttime >= c.laboratory_window_start
   AND chem.charttime <= c.later_information_cutoff_time

WHERE chem.bun IS NOT NULL;

CREATE INDEX tmp_l24_chemistry_events_stay_time_idx
    ON tmp_l24_chemistry_events (stay_id, charttime);

ANALYZE tmp_l24_chemistry_events;


-- =========================================================
-- STEP 12. Select latest BUN by +12 hours and +24 hours
--
-- Tie-breaking:
--   If multiple values share the latest charttime, retain the
--   larger value to make selection deterministic.
-- =========================================================

CREATE TEMP TABLE tmp_l24_bun_12h
ON COMMIT PRESERVE ROWS AS

WITH bun_ranked AS (

    SELECT
        e.subject_id,
        e.stay_id,
        e.hadm_id,
        e.charttime,
        e.bun,

        COUNT(*) OVER (
            PARTITION BY e.stay_id
        ) AS m12_bun_n_by_12h

    FROM tmp_l24_chemistry_events AS e

    INNER JOIN tmp_l24_cohort AS c
        ON c.stay_id = e.stay_id

    WHERE e.charttime <= c.earlier_information_cutoff_time
),

latest_bun AS (

    SELECT DISTINCT ON (stay_id)

        subject_id,
        stay_id,
        hadm_id,

        bun AS m12_bun_last_by_12h,
        charttime AS m12_bun_last_time,
        m12_bun_n_by_12h

    FROM bun_ranked

    ORDER BY
        stay_id,
        charttime DESC,
        bun DESC
)

SELECT
    c.subject_id,
    c.stay_id,
    c.hadm_id,

    b.m12_bun_last_by_12h,
    b.m12_bun_last_time,
    COALESCE(b.m12_bun_n_by_12h, 0) AS m12_bun_n_by_12h

FROM tmp_l24_cohort AS c

LEFT JOIN latest_bun AS b
    ON b.stay_id = c.stay_id;

CREATE UNIQUE INDEX tmp_l24_bun_12h_stay_idx
    ON tmp_l24_bun_12h (stay_id);

ANALYZE tmp_l24_bun_12h;


CREATE TEMP TABLE tmp_l24_bun_24h
ON COMMIT PRESERVE ROWS AS

WITH bun_ranked AS (

    SELECT
        subject_id,
        stay_id,
        hadm_id,
        charttime,
        bun,

        COUNT(*) OVER (
            PARTITION BY stay_id
        ) AS m24_bun_n_by_24h

    FROM tmp_l24_chemistry_events
),

latest_bun AS (

    SELECT DISTINCT ON (stay_id)

        subject_id,
        stay_id,
        hadm_id,

        bun AS m24_bun_last_by_24h,
        charttime AS m24_bun_last_time,
        m24_bun_n_by_24h

    FROM bun_ranked

    ORDER BY
        stay_id,
        charttime DESC,
        bun DESC
)

SELECT
    c.subject_id,
    c.stay_id,
    c.hadm_id,

    b.m24_bun_last_by_24h,
    b.m24_bun_last_time,
    COALESCE(b.m24_bun_n_by_24h, 0) AS m24_bun_n_by_24h

FROM tmp_l24_cohort AS c

LEFT JOIN latest_bun AS b
    ON b.stay_id = c.stay_id;

CREATE UNIQUE INDEX tmp_l24_bun_24h_stay_idx
    ON tmp_l24_bun_24h (stay_id);

ANALYZE tmp_l24_bun_24h;


-- =========================================================
-- STEP 13. Assemble the final paired M12-L24 and M24-L24 dataset
--
-- LEFT JOIN is used so that patients with missing predictor
-- measurements remain in the same 24-hour landmark risk set.
--
-- GCS and IMV are intentionally absent from this script and may
-- be merged later by stay_id using separate cutoff-specific code.
-- =========================================================

CREATE TEMP TABLE tmp_l24_final
ON COMMIT PRESERVE ROWS AS

SELECT
    c.subject_id,
    c.stay_id,
    c.hadm_id,

    c.earlier_information_cutoff_hour,
    c.later_information_cutoff_hour,
    c.landmark_hour,

    COUNT(*) OVER ()::integer AS cohort_n_qc,

    c.admittime,
    c.icu_intime,
    c.icu_outtime,
    c.earlier_information_cutoff_time,
    c.later_vital_window_start_time,
    c.later_information_cutoff_time,
    c.landmark_time,
    c.dischtime,
    c.deathtime,

    -- Fixed predictors shared by M12-L24 and M24-L24
    c.age,
    c.gender,
    c.female,

    -- M12-L24 predictors
    bg.m12_ph,
    bg.m12_pco2,
    v.m12_hr_median_6_12h,
    rr12.m12_rr_last_by_12h,
    v.m12_spo2_median_6_12h,
    bun12.m12_bun_last_by_12h,

    -- M24-L24 predictors
    bg.m24_ph,
    bg.m24_pco2,
    v.m24_hr_median_12_24h,
    rr24.m24_rr_last_by_24h,
    v.m24_spo2_median_12_24h,
    bun24.m24_bun_last_by_24h,

    -- Eligibility-defining paired blood gas retained for audit/QC
    c.eligibility_bg_time,
    c.eligibility_bg_position,
    c.eligibility_hours_from_icu,
    c.eligibility_ph,
    c.eligibility_pco2,

    -- Blood-gas timing and measurement-process variables
    bg.m12_bg_time,
    bg.m24_bg_time,
    bg.paired_bg_n_by_12h,
    bg.paired_bg_n_by_24h,
    bg.new_paired_bg_n_12_24h,
    bg.new_paired_bg_available_12_24h,
    bg.hours_since_latest_paired_bg_at_12h,
    bg.hours_since_latest_paired_bg_at_24h,
    bg.any_post_icu_paired_bg_by_12h,
    bg.any_post_icu_paired_bg_by_24h,
    bg.m12_bg_same_as_eligibility_bg,
    bg.m24_bg_same_as_eligibility_bg,
    bg.m24_bg_carried_forward_from_12h,
    bg.ph_change_12_to_24h,
    bg.pco2_change_12_to_24h,

    -- Vital-sign quality-control variables
    v.m12_hr_n_6_12h,
    rr12.m12_rr_last_time,
    v.m12_rr_n_by_12h,
    v.m12_spo2_n_6_12h,

    v.m24_hr_n_12_24h,
    rr24.m24_rr_last_time,
    v.m24_rr_n_by_24h,
    v.m24_spo2_n_12_24h,

    -- BUN timing and counts
    bun12.m12_bun_last_time,
    bun12.m12_bun_n_by_12h,
    bun24.m24_bun_last_time,
    bun24.m24_bun_n_by_24h,

    -- Additional outcome: 7-day post-landmark in-hospital mortality
    CASE
        WHEN c.deathtime IS NOT NULL
         AND c.deathtime > c.landmark_time
         AND c.deathtime <= c.landmark_time + INTERVAL '7 day'
        THEN 1
        ELSE 0
    END AS death_7d_after_landmark,

    -- PRIMARY manuscript outcome:
    -- 28-day post-landmark in-hospital mortality
    CASE
        WHEN c.deathtime IS NOT NULL
         AND c.deathtime > c.landmark_time
         AND c.deathtime <= c.landmark_time + INTERVAL '28 day'
        THEN 1
        ELSE 0
    END AS death_28d_after_landmark,

    -- Overall in-hospital mortality
    CASE
        WHEN c.hospital_expire_flag = 1 THEN 1
        ELSE 0
    END AS hospital_mortality,

    -- Alive hospital discharge within 7 days after landmark
    CASE
        WHEN c.dischtime IS NOT NULL
         AND c.dischtime > c.landmark_time
         AND c.dischtime <= c.landmark_time + INTERVAL '7 day'
         AND COALESCE(c.hospital_expire_flag, 0) = 0
        THEN 1
        ELSE 0
    END AS discharged_alive_within_7d

FROM tmp_l24_cohort AS c

LEFT JOIN tmp_l24_bg_summary AS bg
    ON bg.stay_id = c.stay_id

LEFT JOIN tmp_l24_vitals AS v
    ON v.stay_id = c.stay_id

LEFT JOIN tmp_l24_rr_last_12h AS rr12
    ON rr12.stay_id = c.stay_id

LEFT JOIN tmp_l24_rr_last_24h AS rr24
    ON rr24.stay_id = c.stay_id

LEFT JOIN tmp_l24_bun_12h AS bun12
    ON bun12.stay_id = c.stay_id

LEFT JOIN tmp_l24_bun_24h AS bun24
    ON bun24.stay_id = c.stay_id;

CREATE UNIQUE INDEX tmp_l24_final_stay_idx
    ON tmp_l24_final (stay_id);

ANALYZE tmp_l24_final;


-- =========================================================
-- STEP 14. Final output
-- =========================================================

SELECT
    *

FROM tmp_l24_final

ORDER BY
    subject_id,
    stay_id;

-- ============================================================================
-- Optional QC: run the queries below separately in the SAME session after the
-- main export. They are commented out so the standalone script still returns
-- exactly one final patient-level result set.
-- Do not proceed if counts, identifiers or predictor values differ from the
-- study snapshot without investigating and documenting the discrepancy.
-- ============================================================================
-- SELECT COUNT(*) AS index_n,
--        COUNT(DISTINCT stay_id) AS index_unique_stays,
--        COUNT(DISTINCT subject_id) AS index_unique_patients
-- FROM tmp_l24_basic;
--
-- SELECT COUNT(*) AS landmark_n,
--        COUNT(DISTINCT stay_id) AS unique_stays,
--        COUNT(DISTINCT subject_id) AS unique_patients,
--        SUM(death_28d_after_landmark) AS primary_events,
--        COUNT(*) FILTER (WHERE m12_ph IS NULL OR m12_pco2 IS NULL
--                             OR m24_ph IS NULL OR m24_pco2 IS NULL)
--            AS missing_required_paired_bg_n,
--        SUM(new_paired_bg_available_12_24h) AS new_paired_bg_n
-- FROM tmp_l24_final;
--
-- SELECT stay_id, charttime, COUNT(*) AS records_at_time
-- FROM tmp_l24_bg_events
-- GROUP BY stay_id, charttime
-- HAVING COUNT(DISTINCT (ph, pco2)) > 1;
-- ============================================================================
