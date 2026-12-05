-- ============================================================================
-- 10_MIMIC_GCS_and_Intubation_QC.sql
-- MIMIC-IV v3.1 | PostgreSQL
--
-- Purpose
--   Reproduce the original 12-h and 24-h GCS predictors and audit their source
--   records, intubation-related verbal scores, and concurrent ventilation
--   intervals in the common 24-h landmark cohort.
--
-- Relationship to other modules
--   * Module 03 is the primary GCS extraction used by the prediction models.
--   * This module copies the original Module 03 cohort and GCS reconstruction
--     logic and adds source-level quality-control variables only.
--   * Sedative medication evidence is extracted separately in Module 11.
--   * Do not overwrite the primary model GCS or IMV variables with this QC file.
--
-- GCS definition retained from the original analysis
--   * Eye itemid 220739: valid numeric values 1-4.
--   * Verbal itemid 223900: valid numeric values 1-5.
--   * Motor itemid 223901: valid numeric values 1-6.
--   * When multiple valid values occur for one component at the same charttime,
--     the maximum value is retained.
--   * A total GCS is calculated only when all three numerical components are
--     available at the same charttime. Components from different times are not
--     combined.
--   * The original numerical verbal value is retained, including value 1 when
--     the source-record label is "No Response-ETT". No score is assigned on
--     the basis of intubation, sedation, or missing components.
--   * The most recent complete GCS from ICU admission through each information
--     cutoff is selected. Timing is based on charttime; storetime is not used.
--
-- Ventilation QC
--   Ventilation intervals are derived from mimiciv_derived.ventilation using the
--   same interval convention as the original respiratory-support extraction:
--   starttime <= assessment time < endtime, with a NULL endtime treated as
--   open-ended through the relevant cutoff. Only 'InvasiveVent' defines IMV.
--   Absence of a matching interval is not proof that intubation was absent.
--
-- Output
--   One row per patient in the common 24-h landmark cohort. The R preparation
--   script expects 87 output fields. Expected cohort size in the study dataset:
--   1,009 unique stays. Export as MIMIC-D.xlsx or MIMIC-D.csv.
--
-- Reproducibility note
--   This public version preserves the executable SQL from the revision module.
--   Only documentation and file naming have been standardized. Patient-level
--   data are not included in the repository.
-- ============================================================================

-- Optional session settings
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';

-- STEP 0. Drop only this task's temporary tables, if present.
DROP TABLE IF EXISTS pg_temp.tmp_mimic_d_by_cutoff;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_d_vent;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_d_raw_by_time;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_d_raw;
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
-- are eligible, matching the first and second L24 scripts.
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
-- STEP 9. Audit all raw GCS component events in the original 0-24h window.
-- Unlike STEP 6, do not remove rows with NULL or invalid valuenum.
-- This includes records that could NOT contribute to the original GCS.
-- Keep the categorical verbal label paired with its numeric source value.
-- =========================================================

CREATE TEMP TABLE tmp_mimic_d_raw
ON COMMIT PRESERVE ROWS AS
SELECT
    c.stay_id,
    ce.charttime,
    ce.itemid,
    ce.valuenum,
    ce.value::text AS raw_value,
    CASE WHEN ce.itemid = 223900 THEN
        COALESCE(ce.value::text, '[NULL]')
        || ' [num=' || COALESCE(ce.valuenum::text, 'NULL') || ']'
    END AS verbal_entry,
    CASE WHEN ce.itemid = 223900
          AND LOWER(BTRIM(ce.value)) = 'no response-ett'
         THEN 1 ELSE 0 END AS ett_label
FROM tmp_gcs24_cohort AS c
INNER JOIN mimiciv_icu.chartevents AS ce
    ON ce.stay_id = c.stay_id
   AND ce.charttime BETWEEN c.icu_intime AND c.landmark_time_24h
   AND ce.itemid IN (220739, 223900, 223901);

CREATE INDEX tmp_mimic_d_raw_stay_time_idx
    ON tmp_mimic_d_raw (stay_id, charttime);
ANALYZE tmp_mimic_d_raw;


-- =========================================================
-- STEP 10. Summarize raw evidence at each GCS charttime.
-- Use STEP 6's original maximum valid values, not newly selected scores.
-- Distinguish all verbal records at that time from records whose numeric
-- value exactly matches the verbal component used by the original model.
-- Conflicts refer to DISTINCT VALID numeric scores at the same charttime.
-- =========================================================

CREATE TEMP TABLE tmp_mimic_d_raw_by_time
ON COMMIT PRESERVE ROWS AS
SELECT
    r.stay_id,
    r.charttime,
    e.gcs_eye,
    e.gcs_verbal,
    e.gcs_motor,
    CASE WHEN e.gcs_eye IS NOT NULL
           AND e.gcs_verbal IS NOT NULL
           AND e.gcs_motor IS NOT NULL THEN 1 ELSE 0 END::integer
        AS complete_valid,
    COUNT(*) FILTER (WHERE r.itemid = 220739
                       AND r.valuenum BETWEEN 1 AND 4)::integer AS valid_eye_n,
    COUNT(*) FILTER (WHERE r.itemid = 223900
                       AND r.valuenum BETWEEN 1 AND 5)::integer AS valid_verbal_n,
    COUNT(*) FILTER (WHERE r.itemid = 223901
                       AND r.valuenum BETWEEN 1 AND 6)::integer AS valid_motor_n,
    COUNT(DISTINCT r.valuenum) FILTER (WHERE r.itemid = 220739
                       AND r.valuenum BETWEEN 1 AND 4)::integer AS distinct_valid_eye_n,
    COUNT(DISTINCT r.valuenum) FILTER (WHERE r.itemid = 223900
                       AND r.valuenum BETWEEN 1 AND 5)::integer AS distinct_valid_verbal_n,
    COUNT(DISTINCT r.valuenum) FILTER (WHERE r.itemid = 223901
                       AND r.valuenum BETWEEN 1 AND 6)::integer AS distinct_valid_motor_n,
    STRING_AGG(DISTINCT r.verbal_entry, ' | ' ORDER BY r.verbal_entry)
        FILTER (WHERE r.itemid = 223900) AS verbal_records,
    STRING_AGG(DISTINCT r.verbal_entry, ' | ' ORDER BY r.verbal_entry)
        FILTER (WHERE r.itemid = 223900 AND r.valuenum = e.gcs_verbal)
        AS verbal_records_matching_used_score,
    COUNT(*) FILTER (WHERE r.ett_label = 1)::integer AS ett_label_n,
    COUNT(*) FILTER (WHERE r.ett_label = 1 AND r.valuenum = 1)::integer
        AS ett_numeric1_n,
    COUNT(*) FILTER (WHERE r.ett_label = 1 AND r.valuenum = e.gcs_verbal)::integer
        AS ett_matching_used_score_n
FROM tmp_mimic_d_raw AS r
LEFT JOIN tmp_gcs24_events AS e
    ON e.stay_id = r.stay_id AND e.charttime = r.charttime
GROUP BY r.stay_id, r.charttime, e.gcs_eye, e.gcs_verbal, e.gcs_motor;

CREATE UNIQUE INDEX tmp_mimic_d_raw_by_time_idx
    ON tmp_mimic_d_raw_by_time (stay_id, charttime);
ANALYZE tmp_mimic_d_raw_by_time;


-- =========================================================
-- STEP 11. Ventilation intervals overlapping ICU admission through +24h.
-- Same status set and overlap convention as original MIMIC-02.
-- Do not force a single status if the derived intervals overlap.
-- =========================================================

CREATE TEMP TABLE tmp_mimic_d_vent
ON COMMIT PRESERVE ROWS AS
SELECT
    c.stay_id,
    v.starttime,
    v.endtime,
    v.ventilation_status
FROM tmp_gcs24_cohort AS c
INNER JOIN mimiciv_derived.ventilation AS v
    ON v.stay_id = c.stay_id
   AND v.starttime <= c.landmark_time_24h
   AND COALESCE(v.endtime, c.landmark_time_24h + INTERVAL '1 second')
       > c.icu_intime
WHERE v.ventilation_status IN (
    'InvasiveVent', 'NonInvasiveVent', 'Tracheostomy',
    'HFNC', 'SupplementalOxygen', 'None'
);

CREATE INDEX tmp_mimic_d_vent_stay_time_idx
    ON tmp_mimic_d_vent (stay_id, starttime, endtime);
ANALYZE tmp_mimic_d_vent;


-- =========================================================
-- STEP 12. Separate audits for the original 12h and 24h cutoffs.
-- Exactly two rows per stay here, including patients with missing GCS.
-- A selected GCS and the most recent raw timestamp are NOT necessarily
-- the same. The latter is retained to inspect incomplete observations.
-- Window counts count distinct timestamps, not individual chart rows.
-- =========================================================

CREATE TEMP TABLE tmp_mimic_d_by_cutoff
ON COMMIT PRESERVE ROWS AS
WITH cutoffs AS (
    SELECT
        c.stay_id,
        c.icu_intime,
        c.landmark_time_24h,
        x.cutoff_hour,
        x.cutoff_time,
        x.gcs_total,
        x.gcs_time
    FROM tmp_gcs24_cohort AS c
    INNER JOIN tmp_gcs24_final AS f ON f.stay_id = c.stay_id
    CROSS JOIN LATERAL (
        VALUES
            (12, c.landmark_time_12h, f.gcs_last_12h, f.gcs_last_time_12h),
            (24, c.landmark_time_24h, f.gcs_last_24h, f.gcs_last_time_24h)
    ) AS x(cutoff_hour, cutoff_time, gcs_total, gcs_time)
)
SELECT
    c.stay_id,
    c.cutoff_hour,
    c.cutoff_time,
    c.gcs_total AS gcs_last,
    c.gcs_time AS gcs_last_time,
    ROUND((EXTRACT(EPOCH FROM (c.cutoff_time - c.gcs_time))/3600.0)::numeric, 3)
        AS gcs_age_hours,
    s.gcs_eye AS gcs_eye_used,
    s.gcs_verbal AS gcs_verbal_used,
    s.gcs_motor AS gcs_motor_used,
    CASE WHEN c.gcs_total IS NOT NULL THEN 'same_charttime_components' END
        AS gcs_source,
    CASE WHEN c.gcs_total IS NOT NULL THEN
        CASE WHEN s.complete_valid = 1
               AND (s.gcs_eye + s.gcs_verbal + s.gcs_motor)::integer = c.gcs_total
               AND c.gcs_time BETWEEN c.icu_intime AND c.cutoff_time
             THEN 1 ELSE 0 END
    END::integer AS gcs_reconstruction_match,
    s.verbal_records AS gcs_verbal_all_records,
    s.verbal_records_matching_used_score AS gcs_verbal_used_records,
    CASE WHEN c.gcs_time IS NOT NULL THEN
        CASE WHEN s.gcs_verbal = 1 THEN 1 ELSE 0 END
    END::integer AS gcs_verbal_used_is1,
    CASE WHEN c.gcs_time IS NOT NULL THEN
        CASE WHEN s.ett_label_n > 0 THEN 1 ELSE 0 END
    END::integer AS gcs_ett_label_same_time,
    CASE WHEN c.gcs_time IS NOT NULL THEN
        CASE WHEN s.ett_matching_used_score_n > 0 THEN 1 ELSE 0 END
    END::integer AS gcs_ett_label_matching_used_v,
    CASE WHEN c.gcs_time IS NOT NULL THEN
        CASE WHEN s.distinct_valid_eye_n > 1
               OR s.distinct_valid_verbal_n > 1
               OR s.distinct_valid_motor_n > 1 THEN 1 ELSE 0 END
    END::integer AS gcs_same_time_score_conflict,
    s.distinct_valid_eye_n AS gcs_eye_distinct_valid_n,
    s.distinct_valid_verbal_n AS gcs_verbal_distinct_valid_n,
    s.distinct_valid_motor_n AS gcs_motor_distinct_valid_n,

    w.raw_times_n AS gcs_window_raw_times_n,
    w.complete_times_n AS gcs_window_complete_times_n,
    w.missing_valid_v_times_n AS gcs_window_missing_valid_v_times_n,
    w.ett_times_n AS gcs_window_ett_times_n,
    w.ett_numeric1_times_n AS gcs_window_ett_numeric1_times_n,
    w.ett_incomplete_times_n AS gcs_window_ett_incomplete_times_n,
    w.ett_no_valid_v_times_n AS gcs_window_ett_no_valid_v_times_n,
    w.conflict_times_n AS gcs_window_conflict_times_n,
    CASE
        WHEN c.gcs_total IS NOT NULL THEN 'complete_gcs_selected'
        WHEN w.raw_times_n = 0 THEN 'no_raw_gcs_record'
        ELSE 'no_complete_valid_same_time_triplet'
    END AS gcs_availability,
    l.charttime AS gcs_latest_raw_time,
    l.verbal_records AS gcs_latest_raw_verbal_records,
    l.complete_valid AS gcs_latest_raw_complete,
    l.valid_eye_n AS gcs_latest_raw_valid_eye_n,
    l.valid_verbal_n AS gcs_latest_raw_valid_verbal_n,
    l.valid_motor_n AS gcs_latest_raw_valid_motor_n,

    CASE WHEN c.gcs_time IS NOT NULL THEN vg.interval_n END::integer
        AS vent_interval_n_at_gcs,
    vg.statuses AS vent_statuses_at_gcs,
    CASE WHEN c.gcs_time IS NOT NULL THEN
        CASE WHEN vg.imv_n > 0 THEN 1 ELSE 0 END
    END::integer AS imv_at_gcs,
    vc.interval_n AS vent_interval_n_at_cutoff,
    vc.statuses AS vent_statuses_at_cutoff,
    CASE WHEN vc.imv_n > 0 THEN 1 ELSE 0 END::integer AS imv_status_at_cutoff
FROM cutoffs AS c
LEFT JOIN tmp_mimic_d_raw_by_time AS s
    ON s.stay_id = c.stay_id AND s.charttime = c.gcs_time
LEFT JOIN LATERAL (
    SELECT
        COUNT(*)::integer AS raw_times_n,
        COUNT(*) FILTER (WHERE t.complete_valid = 1)::integer AS complete_times_n,
        COUNT(*) FILTER (WHERE t.valid_verbal_n = 0)::integer AS missing_valid_v_times_n,
        COUNT(*) FILTER (WHERE t.ett_label_n > 0)::integer AS ett_times_n,
        COUNT(*) FILTER (WHERE t.ett_numeric1_n > 0)::integer AS ett_numeric1_times_n,
        COUNT(*) FILTER (WHERE t.ett_label_n > 0 AND t.complete_valid = 0)::integer
            AS ett_incomplete_times_n,
        COUNT(*) FILTER (WHERE t.ett_label_n > 0 AND t.valid_verbal_n = 0)::integer
            AS ett_no_valid_v_times_n,
        COUNT(*) FILTER (WHERE t.distinct_valid_eye_n > 1
                            OR t.distinct_valid_verbal_n > 1
                            OR t.distinct_valid_motor_n > 1)::integer AS conflict_times_n
    FROM tmp_mimic_d_raw_by_time AS t
    WHERE t.stay_id = c.stay_id AND t.charttime <= c.cutoff_time
) AS w ON TRUE
LEFT JOIN LATERAL (
    SELECT
        t.charttime,
        t.verbal_records,
        t.complete_valid,
        t.valid_eye_n,
        t.valid_verbal_n,
        t.valid_motor_n
    FROM tmp_mimic_d_raw_by_time AS t
    WHERE t.stay_id = c.stay_id AND t.charttime <= c.cutoff_time
    ORDER BY t.charttime DESC
    LIMIT 1
) AS l ON TRUE
LEFT JOIN LATERAL (
    SELECT
        COUNT(*)::integer AS interval_n,
        COUNT(*) FILTER (WHERE v.ventilation_status = 'InvasiveVent')::integer AS imv_n,
        STRING_AGG(DISTINCT v.ventilation_status::text, ' | '
                   ORDER BY v.ventilation_status::text) AS statuses
    FROM tmp_mimic_d_vent AS v
    WHERE v.stay_id = c.stay_id
      AND v.starttime <= c.gcs_time
      AND COALESCE(v.endtime, c.landmark_time_24h + INTERVAL '1 second') > c.gcs_time
) AS vg ON TRUE
LEFT JOIN LATERAL (
    SELECT
        COUNT(*)::integer AS interval_n,
        COUNT(*) FILTER (WHERE v.ventilation_status = 'InvasiveVent')::integer AS imv_n,
        STRING_AGG(DISTINCT v.ventilation_status::text, ' | '
                   ORDER BY v.ventilation_status::text) AS statuses
    FROM tmp_mimic_d_vent AS v
    WHERE v.stay_id = c.stay_id
      AND v.starttime <= c.cutoff_time
      AND COALESCE(v.endtime, c.landmark_time_24h + INTERVAL '1 second') > c.cutoff_time
) AS vc ON TRUE;

CREATE UNIQUE INDEX tmp_mimic_d_by_cutoff_idx
    ON tmp_mimic_d_by_cutoff (stay_id, cutoff_hour);
ANALYZE tmp_mimic_d_by_cutoff;


-- =========================================================
-- STEP 13. Final paired export, one row per original landmark stay.
-- The original gcs_last_* and gcs_last_time_* names are retained for
-- exact comparison with the original workbook. All QC variables have
-- explicit 12h/24h suffixes; imv_status_* matches original MIMIC-02.
-- Do not overwrite the original model variables with this audit file.
-- =========================================================

SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,
    c.icu_intime,
    c.landmark_hour,
    f.cohort_n_qc,
    q12.cutoff_time AS landmark_time_12h,
    q12.gcs_last AS gcs_last_12h,
    q12.gcs_last_time AS gcs_last_time_12h,
    q12.gcs_age_hours AS gcs_age_hours_12h,
    q12.gcs_eye_used AS gcs_eye_used_12h,
    q12.gcs_verbal_used AS gcs_verbal_used_12h,
    q12.gcs_motor_used AS gcs_motor_used_12h,
    q12.gcs_source AS gcs_source_12h,
    q12.gcs_reconstruction_match AS gcs_reconstruction_match_12h,
    q12.gcs_verbal_all_records AS gcs_verbal_all_records_12h,
    q12.gcs_verbal_used_records AS gcs_verbal_used_records_12h,
    q12.gcs_verbal_used_is1 AS gcs_verbal_used_is1_12h,
    q12.gcs_ett_label_same_time AS gcs_ett_label_same_time_12h,
    q12.gcs_ett_label_matching_used_v AS gcs_ett_label_matching_used_v_12h,
    q12.gcs_same_time_score_conflict AS gcs_same_time_score_conflict_12h,
    q12.gcs_eye_distinct_valid_n AS gcs_eye_distinct_valid_n_12h,
    q12.gcs_verbal_distinct_valid_n AS gcs_verbal_distinct_valid_n_12h,
    q12.gcs_motor_distinct_valid_n AS gcs_motor_distinct_valid_n_12h,
    q12.gcs_window_raw_times_n AS gcs_window_raw_times_n_12h,
    q12.gcs_window_complete_times_n AS gcs_window_complete_times_n_12h,
    q12.gcs_window_missing_valid_v_times_n AS gcs_window_missing_valid_v_times_n_12h,
    q12.gcs_window_ett_times_n AS gcs_window_ett_times_n_12h,
    q12.gcs_window_ett_numeric1_times_n AS gcs_window_ett_numeric1_times_n_12h,
    q12.gcs_window_ett_incomplete_times_n AS gcs_window_ett_incomplete_times_n_12h,
    q12.gcs_window_ett_no_valid_v_times_n AS gcs_window_ett_no_valid_v_times_n_12h,
    q12.gcs_window_conflict_times_n AS gcs_window_conflict_times_n_12h,
    q12.gcs_availability AS gcs_availability_12h,
    q12.gcs_latest_raw_time AS gcs_latest_raw_time_12h,
    q12.gcs_latest_raw_verbal_records AS gcs_latest_raw_verbal_records_12h,
    q12.gcs_latest_raw_complete AS gcs_latest_raw_complete_12h,
    q12.gcs_latest_raw_valid_eye_n AS gcs_latest_raw_valid_eye_n_12h,
    q12.gcs_latest_raw_valid_verbal_n AS gcs_latest_raw_valid_verbal_n_12h,
    q12.gcs_latest_raw_valid_motor_n AS gcs_latest_raw_valid_motor_n_12h,
    q12.vent_interval_n_at_gcs AS vent_interval_n_at_gcs_12h,
    q12.vent_statuses_at_gcs AS vent_statuses_at_gcs_12h,
    q12.imv_at_gcs AS imv_at_gcs_12h,
    q12.vent_interval_n_at_cutoff AS vent_interval_n_at_cutoff_12h,
    q12.vent_statuses_at_cutoff AS vent_statuses_at_cutoff_12h,
    q12.imv_status_at_cutoff AS imv_status_12h,
    q24.cutoff_time AS landmark_time_24h,
    q24.gcs_last AS gcs_last_24h,
    q24.gcs_last_time AS gcs_last_time_24h,
    q24.gcs_age_hours AS gcs_age_hours_24h,
    q24.gcs_eye_used AS gcs_eye_used_24h,
    q24.gcs_verbal_used AS gcs_verbal_used_24h,
    q24.gcs_motor_used AS gcs_motor_used_24h,
    q24.gcs_source AS gcs_source_24h,
    q24.gcs_reconstruction_match AS gcs_reconstruction_match_24h,
    q24.gcs_verbal_all_records AS gcs_verbal_all_records_24h,
    q24.gcs_verbal_used_records AS gcs_verbal_used_records_24h,
    q24.gcs_verbal_used_is1 AS gcs_verbal_used_is1_24h,
    q24.gcs_ett_label_same_time AS gcs_ett_label_same_time_24h,
    q24.gcs_ett_label_matching_used_v AS gcs_ett_label_matching_used_v_24h,
    q24.gcs_same_time_score_conflict AS gcs_same_time_score_conflict_24h,
    q24.gcs_eye_distinct_valid_n AS gcs_eye_distinct_valid_n_24h,
    q24.gcs_verbal_distinct_valid_n AS gcs_verbal_distinct_valid_n_24h,
    q24.gcs_motor_distinct_valid_n AS gcs_motor_distinct_valid_n_24h,
    q24.gcs_window_raw_times_n AS gcs_window_raw_times_n_24h,
    q24.gcs_window_complete_times_n AS gcs_window_complete_times_n_24h,
    q24.gcs_window_missing_valid_v_times_n AS gcs_window_missing_valid_v_times_n_24h,
    q24.gcs_window_ett_times_n AS gcs_window_ett_times_n_24h,
    q24.gcs_window_ett_numeric1_times_n AS gcs_window_ett_numeric1_times_n_24h,
    q24.gcs_window_ett_incomplete_times_n AS gcs_window_ett_incomplete_times_n_24h,
    q24.gcs_window_ett_no_valid_v_times_n AS gcs_window_ett_no_valid_v_times_n_24h,
    q24.gcs_window_conflict_times_n AS gcs_window_conflict_times_n_24h,
    q24.gcs_availability AS gcs_availability_24h,
    q24.gcs_latest_raw_time AS gcs_latest_raw_time_24h,
    q24.gcs_latest_raw_verbal_records AS gcs_latest_raw_verbal_records_24h,
    q24.gcs_latest_raw_complete AS gcs_latest_raw_complete_24h,
    q24.gcs_latest_raw_valid_eye_n AS gcs_latest_raw_valid_eye_n_24h,
    q24.gcs_latest_raw_valid_verbal_n AS gcs_latest_raw_valid_verbal_n_24h,
    q24.gcs_latest_raw_valid_motor_n AS gcs_latest_raw_valid_motor_n_24h,
    q24.vent_interval_n_at_gcs AS vent_interval_n_at_gcs_24h,
    q24.vent_statuses_at_gcs AS vent_statuses_at_gcs_24h,
    q24.imv_at_gcs AS imv_at_gcs_24h,
    q24.vent_interval_n_at_cutoff AS vent_interval_n_at_cutoff_24h,
    q24.vent_statuses_at_cutoff AS vent_statuses_at_cutoff_24h,
    q24.imv_status_at_cutoff AS imv_status_24h,
    CASE WHEN q12.gcs_last_time IS NOT NULL AND q24.gcs_last_time = q12.gcs_last_time THEN 1 ELSE 0 END::integer AS gcs_24h_same_observation_as_12h,
    CASE WHEN q12.gcs_last_time IS NOT NULL AND q24.gcs_last_time IS NOT NULL AND q24.gcs_last_time < q12.gcs_last_time THEN 1 ELSE 0 END::integer AS gcs_time_order_violation_qc,
    CASE WHEN q12.cutoff_hour = 12 AND q24.cutoff_hour = 24 THEN 1 ELSE 0 END::integer AS both_cutoff_rows_present_qc
FROM tmp_gcs24_cohort AS c
INNER JOIN tmp_gcs24_final AS f ON f.stay_id = c.stay_id
LEFT JOIN tmp_mimic_d_by_cutoff AS q12
    ON q12.stay_id = c.stay_id AND q12.cutoff_hour = 12
LEFT JOIN tmp_mimic_d_by_cutoff AS q24
    ON q24.stay_id = c.stay_id AND q24.cutoff_hour = 24
ORDER BY c.subject_id, c.stay_id;
