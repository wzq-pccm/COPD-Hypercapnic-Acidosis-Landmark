-- ============================================================================
-- 06 | MIMIC-IV: Early paired blood-gas availability and index-cohort features
-- Database: MIMIC-IV v3.1 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original MIMIC-06.txt (historical S3 extraction; now the
-- patient-level source for Supplementary Table S2). The original executable
-- extraction, output schema, and snapshot QC assertions are retained.
-- DROP TABLE statements are explicitly scoped to the session's temp schema.
-- This script is standalone. Run the entire file in ONE PostgreSQL session
-- with execution configured to stop on error. No permanent tables are altered.
--
-- Required source relations:
--   mimiciv_hosp.diagnoses_icd, mimiciv_hosp.admissions, mimiciv_hosp.patients;
--   mimiciv_derived.icustay_detail, mimiciv_derived.age, mimiciv_derived.bg,
--   mimiciv_derived.vitalsign, mimiciv_derived.chemistry,
--   mimiciv_derived.complete_blood_count, mimiciv_derived.urine_output,
--   mimiciv_derived.ventilation, mimiciv_derived.vasoactive_agent;
--   mimiciv_icu.chartevents.
-- The historical generation version of the derived concepts is not recorded
-- in the supplied script. Document the local versions when rerunning.
--
-- Cohort: one earliest qualifying first ICU stay per adult with recorded
-- COPD-related ICD-9/10 diagnoses, BEFORE applying the blood-gas or 24-hour
-- landmark eligibility criteria. All 9,111 selected index stays are retained.
-- Baseline blood-gas window: ICU -12 h through +6 h (inclusive), same admission.
-- The historical grouping field any_strict_art_bg_available identifies any
-- record labelled ART. after UPPER/BTRIM, irrespective of pH/PaCO2 completeness.
-- The field complete_strict_art_pair_available requires both pH and PaCO2
-- on the same ART. row. These definitions are not generally interchangeable.
-- In the study snapshot both flags identify the same 3,835 stays; R0 checks
-- equality at the patient level. The final S2 describes complete paired
-- blood-gas availability. Investigate any disagreement on a local rerun;
-- do not silently broaden specimen criteria or redefine the historical group.
--
-- Clinical descriptions: median HR and SpO2, latest RR and complete GCS
-- during ICU 0-6 h; latest BUN during -6 to +6 h; IMV status at +6 h;
-- historical derived NIV/vasopressor evidence during 0-6 h; ICU and overall
-- in-hospital mortality and length of stay. Additional laboratory and QC
-- fields are retained for the historical input schema. No predictor-missingness
-- exclusion or imputation is performed. Early clinical windows are not a
-- requirement to survive or remain in the ICU for 6 h. Recorded charttime
-- and derived intervals do not establish real-time availability.
--
-- IMPORTANT: niv_any_0_6h and vasopressor_any_0_6h are the original derived
-- flags, retained for R0 source QC. The final revised S2 NIV and vasopressor
-- rows use group-level documented-evidence counts from module 11 (MIMIC-E),
-- not the historical flags from this script. R1 combines the original
-- patient-level descriptions and the revised aggregate treatment counts;
-- it does not fabricate revised patient-level treatment flags.
--
-- Output: tmp_s3_art_patient, one row per index ICU stay; 64 columns.
-- Historical temp-table and output field names are retained for compatibility.
-- Export ALL rows from the final SELECT (not a 1,000-row client preview).
-- Suggested local export: MIMIC-06.csv or MIMIC-06.xlsx. This is the upstream
-- patient-level S2 input, separate from the integrated 24-h modeling workbook.
-- Map the export to the MIMIC_origS2 input in the R data-preparation script.
--
-- Study-snapshot QC targets: 9,111 index stays, 3,835 with ART. and 5,276
-- without ART., 3,835 complete paired ART. records at the stay level, and
-- 1,009 final landmark stays. The original DO block raises an exception if
-- these targets are not met; no rows are manufactured or removed to meet them.
-- Verify the landmark subset identifiers against module 01 and group totals
-- against modules 09 and 11. Aggregate agreement alone is not row-level QC.
--
-- Data governance: this export contains credentialed patient-level records.
-- Keep data, identifiers and intermediate tables local; publish only code.
-- ============================================================================

-- Optional settings if permitted by your database administrator:
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';

-- ============================================================================
-- STEP 0. Clear this script's temporary flow-audit tables.
-- ============================================================================
DROP TABLE IF EXISTS pg_temp.tmp_mflow_validation;
DROP TABLE IF EXISTS pg_temp.tmp_mflow_stage_counts;
DROP TABLE IF EXISTS pg_temp.tmp_mflow_patient_audit;
DROP TABLE IF EXISTS pg_temp.tmp_mflow_nearest_art_pair;
DROP TABLE IF EXISTS pg_temp.tmp_mflow_art_pairs;
DROP TABLE IF EXISTS pg_temp.tmp_mflow_bg_summary;
DROP TABLE IF EXISTS pg_temp.tmp_mflow_bg_events;
DROP TABLE IF EXISTS pg_temp.tmp_mflow_index_stay;
DROP TABLE IF EXISTS pg_temp.tmp_mflow_all_copd_icu;
DROP TABLE IF EXISTS pg_temp.tmp_mflow_copd_hadm;

-- ============================================================================
-- 1. All hospital admissions carrying locked COPD diagnosis codes.
-- ============================================================================
CREATE TEMP TABLE tmp_mflow_copd_hadm
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT d.hadm_id
FROM mimiciv_hosp.diagnoses_icd AS d
WHERE
    (d.icd_version = 9 AND d.icd_code IN
        ('49120', '49121', '49122', '4918', '4919', '4928', '496'))
    OR
    (d.icd_version = 10 AND d.icd_code IN
        ('J440', 'J441', 'J448', 'J449',
         'J430', 'J431', 'J432', 'J438', 'J439'));

CREATE UNIQUE INDEX tmp_mflow_copd_hadm_pk
    ON tmp_mflow_copd_hadm (hadm_id);
ANALYZE tmp_mflow_copd_hadm;

-- ============================================================================
-- 2. All ADULT COPD-related ICU stays (the first flowchart denominator).
--    Retain repeated ICU stays at this stage.
-- ============================================================================
CREATE TEMP TABLE tmp_mflow_all_copd_icu
ON COMMIT PRESERVE ROWS AS
SELECT
    icu.subject_id,
    icu.hadm_id,
    icu.stay_id,
    icu.icu_intime,
    icu.icu_outtime,
    icu.first_icu_stay,
    adm.admittime,
    adm.dischtime,
    adm.deathtime,
    adm.hospital_expire_flag,
    age.age
FROM mimiciv_derived.icustay_detail AS icu
INNER JOIN tmp_mflow_copd_hadm AS d
    ON d.hadm_id = icu.hadm_id
INNER JOIN mimiciv_derived.age AS age
    ON age.hadm_id = icu.hadm_id
INNER JOIN mimiciv_hosp.admissions AS adm
    ON adm.hadm_id = icu.hadm_id
WHERE age.age BETWEEN 18 AND 120;

CREATE UNIQUE INDEX tmp_mflow_all_copd_icu_stay_pk
    ON tmp_mflow_all_copd_icu (stay_id);
CREATE INDEX tmp_mflow_all_copd_icu_subject_idx
    ON tmp_mflow_all_copd_icu (subject_id, icu_intime);
ANALYZE tmp_mflow_all_copd_icu;

-- ============================================================================
-- 3. One earliest qualifying first ICU stay per patient.
--    No blood-gas requirement is used to choose the index stay.
-- ============================================================================
CREATE TEMP TABLE tmp_mflow_index_stay
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (s.subject_id)
    s.subject_id,
    s.hadm_id,
    s.stay_id,
    s.icu_intime,
    s.icu_outtime,
    s.admittime,
    s.dischtime,
    s.deathtime,
    s.hospital_expire_flag,
    s.age,
    s.icu_intime - INTERVAL '12 hour' AS bg_window_start,
    s.icu_intime + INTERVAL '6 hour' AS bg_window_end,
    s.icu_intime + INTERVAL '24 hour' AS landmark_time
FROM tmp_mflow_all_copd_icu AS s
WHERE s.first_icu_stay = TRUE
ORDER BY s.subject_id, s.icu_intime ASC, s.stay_id ASC;

CREATE UNIQUE INDEX tmp_mflow_index_stay_stay_pk
    ON tmp_mflow_index_stay (stay_id);
CREATE UNIQUE INDEX tmp_mflow_index_stay_subject_pk
    ON tmp_mflow_index_stay (subject_id);
CREATE INDEX tmp_mflow_index_stay_hadm_idx
    ON tmp_mflow_index_stay (hadm_id);
ANALYZE tmp_mflow_index_stay;

-- ============================================================================
-- 4. Read EVERY blood-gas row in the baseline time window.
--    Specimen field auto-detection is limited to 'specimen'/'specimen_type'.
--    This handles either physical table/view column name and refuses to
--    guess if neither exists. Every row retains its original specimen code.
-- ============================================================================
DO $mflow$
DECLARE
    specimen_col text;
BEGIN
    SELECT a.attname
    INTO specimen_col
    FROM pg_catalog.pg_attribute AS a
    INNER JOIN pg_catalog.pg_class AS c ON c.oid = a.attrelid
    INNER JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'mimiciv_derived'
      AND c.relname = 'bg'
      AND a.attnum > 0
      AND NOT a.attisdropped
      AND a.attname IN ('specimen', 'specimen_type')
    ORDER BY CASE WHEN a.attname = 'specimen' THEN 1 ELSE 2 END
    LIMIT 1;

    IF specimen_col IS NULL THEN
        RAISE EXCEPTION
            'mimiciv_derived.bg has neither specimen nor specimen_type. Inspect source columns; strict ART. filtering cannot be assumed.';
    END IF;

    RAISE NOTICE 'Source specimen column: mimiciv_derived.bg.%', specimen_col;

    EXECUTE format($query$
        CREATE TEMP TABLE tmp_mflow_bg_events
        ON COMMIT PRESERVE ROWS AS
        SELECT
            b.subject_id,
            b.hadm_id,
            b.stay_id,
            b.icu_intime,
            bg.charttime,
            bg.ph,
            bg.pco2,
            NULLIF(BTRIM(bg.%1$I::text), '') AS specimen_raw,
            UPPER(BTRIM(bg.%1$I::text)) AS specimen_code
        FROM tmp_mflow_index_stay AS b
        INNER JOIN mimiciv_derived.bg AS bg
            ON bg.subject_id = b.subject_id
           AND bg.hadm_id = b.hadm_id
           AND bg.charttime >= b.bg_window_start
           AND bg.charttime <= b.bg_window_end
    $query$, specimen_col);
END
$mflow$;

CREATE INDEX tmp_mflow_bg_events_stay_time_idx
    ON tmp_mflow_bg_events (stay_id, charttime);
ANALYZE tmp_mflow_bg_events;

-- ============================================================================
-- 5. Blood-gas counts for EVERY selected index patient, including zero.
--    The primary flowchart uses ART. rows, not BG from other specimens.
-- ============================================================================
CREATE TEMP TABLE tmp_mflow_bg_summary
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.hadm_id,
    b.stay_id,
    COUNT(e.charttime)::integer AS all_bg_rows_n,
    COUNT(e.charttime) FILTER (
        WHERE e.specimen_code = 'ART.'
    )::integer AS art_bg_rows_n,
    COUNT(e.charttime) FILTER (
        WHERE e.specimen_code IS DISTINCT FROM 'ART.'
    )::integer AS nonart_or_unknown_bg_rows_n,
    COUNT(e.charttime) FILTER (
        WHERE e.specimen_code = 'ART.' AND e.ph IS NOT NULL
    )::integer AS art_ph_nonmissing_rows_n,
    COUNT(e.charttime) FILTER (
        WHERE e.specimen_code = 'ART.' AND e.pco2 IS NOT NULL
    )::integer AS art_pco2_nonmissing_rows_n,
    COUNT(e.charttime) FILTER (
        WHERE e.specimen_code = 'ART.'
          AND e.ph IS NOT NULL AND e.pco2 IS NOT NULL
    )::integer AS art_complete_pair_rows_n,
    COUNT(e.charttime) FILTER (
        WHERE e.specimen_code = 'ART.'
          AND e.ph IS NOT NULL AND e.pco2 IS NULL
    )::integer AS art_ph_only_rows_n,
    COUNT(e.charttime) FILTER (
        WHERE e.specimen_code = 'ART.'
          AND e.ph IS NULL AND e.pco2 IS NOT NULL
    )::integer AS art_pco2_only_rows_n,
    COUNT(e.charttime) FILTER (
        WHERE e.specimen_code IS DISTINCT FROM 'ART.'
          AND e.ph IS NOT NULL AND e.pco2 IS NOT NULL
    )::integer AS nonart_or_unknown_complete_pair_rows_n,
    COUNT(e.charttime) FILTER (
        WHERE e.specimen_code = 'ART.'
          AND e.ph IS NOT NULL AND e.pco2 IS NOT NULL
          AND e.ph < 7.35 AND e.pco2 > 45
    )::integer AS any_art_acidotic_pair_rows_n
FROM tmp_mflow_index_stay AS b
LEFT JOIN tmp_mflow_bg_events AS e
    ON e.stay_id = b.stay_id
GROUP BY b.subject_id, b.hadm_id, b.stay_id;

CREATE UNIQUE INDEX tmp_mflow_bg_summary_stay_pk
    ON tmp_mflow_bg_summary (stay_id);
ANALYZE tmp_mflow_bg_summary;

-- ============================================================================
-- 6. COMPLETE same-row arterial pairs ONLY. Closest valid pair is chosen
--    independently of acidosis; do NOT select the closest acidotic pair.
--    Historical tie rule: absolute distance, earlier charttime, then pH and
--    PaCO2 ascending. Exact-time conflicting records warrant local QC against
--    module 01, which does not add the latter two tie-breakers.
-- ============================================================================
CREATE TEMP TABLE tmp_mflow_art_pairs
ON COMMIT PRESERVE ROWS AS
SELECT
    e.subject_id,
    e.hadm_id,
    e.stay_id,
    e.icu_intime,
    e.charttime,
    e.ph,
    e.pco2,
    ABS(EXTRACT(EPOCH FROM (e.charttime - e.icu_intime)))
        AS absolute_seconds_from_icu
FROM tmp_mflow_bg_events AS e
WHERE e.specimen_code = 'ART.'
  AND e.ph IS NOT NULL
  AND e.pco2 IS NOT NULL;

CREATE INDEX tmp_mflow_art_pairs_stay_time_idx
    ON tmp_mflow_art_pairs (stay_id, charttime);
ANALYZE tmp_mflow_art_pairs;

CREATE TEMP TABLE tmp_mflow_nearest_art_pair
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (p.stay_id)
    p.subject_id,
    p.hadm_id,
    p.stay_id,
    p.charttime AS eligibility_art_time,
    p.ph AS eligibility_ph,
    p.pco2 AS eligibility_pco2,
    ROUND(
        (EXTRACT(EPOCH FROM (p.charttime - p.icu_intime)) / 3600.0)::numeric,
        3
    ) AS eligibility_hours_from_icu,
    CASE
        WHEN p.charttime < p.icu_intime THEN 'pre_icu'
        WHEN p.charttime = p.icu_intime THEN 'at_icu'
        ELSE 'post_icu'
    END AS eligibility_art_position,
    CASE WHEN p.ph < 7.35 AND p.pco2 > 45 THEN 1 ELSE 0 END::integer
        AS meets_hypercapnic_acidosis
FROM tmp_mflow_art_pairs AS p
ORDER BY
    p.stay_id,
    p.absolute_seconds_from_icu ASC,
    p.charttime ASC,
    p.ph ASC,
    p.pco2 ASC;

CREATE UNIQUE INDEX tmp_mflow_nearest_art_pair_stay_pk
    ON tmp_mflow_nearest_art_pair (stay_id);
ANALYZE tmp_mflow_nearest_art_pair;

-- ============================================================================
-- 7. One row per index patient: complete flow and landmark status.
--    Mutually exclusive L24 exit priority:
--        death <=24h -> hospital discharge <=24h -> ICU discharge <=24h.
--    This is a count-reporting convention; all three raw flags are retained.
-- ============================================================================
CREATE TEMP TABLE tmp_mflow_patient_audit
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.hadm_id,
    b.stay_id,
    b.age,
    b.icu_intime,
    b.icu_outtime,
    b.admittime,
    b.dischtime,
    b.deathtime,
    b.hospital_expire_flag,
    b.bg_window_start,
    b.bg_window_end,
    b.landmark_time,

    s.all_bg_rows_n,
    s.art_bg_rows_n,
    s.nonart_or_unknown_bg_rows_n,
    s.art_ph_nonmissing_rows_n,
    s.art_pco2_nonmissing_rows_n,
    s.art_complete_pair_rows_n,
    s.art_ph_only_rows_n,
    s.art_pco2_only_rows_n,
    s.nonart_or_unknown_complete_pair_rows_n,
    s.any_art_acidotic_pair_rows_n,

    (s.all_bg_rows_n > 0)::integer AS any_bg_record_available,
    (s.art_bg_rows_n > 0)::integer AS any_strict_art_bg_available,
    (s.art_complete_pair_rows_n > 0)::integer
        AS complete_strict_art_pair_available,

    p.eligibility_art_time,
    p.eligibility_ph,
    p.eligibility_pco2,
    p.eligibility_hours_from_icu,
    p.eligibility_art_position,
    COALESCE(p.meets_hypercapnic_acidosis, 0)::integer
        AS selected_art_pair_has_acidosis,

    -- Raw L24 failure flags, not mutually exclusive.
    (b.deathtime IS NOT NULL AND b.deathtime <= b.landmark_time)::integer
        AS l24_died_by_landmark,
    (b.dischtime IS NOT NULL AND b.dischtime <= b.landmark_time)::integer
        AS l24_hospital_discharge_by_landmark,
    (b.icu_outtime IS NOT NULL AND b.icu_outtime <= b.landmark_time)::integer
        AS l24_icu_discharge_by_landmark,

    -- Mutually exclusive first applicable L24 exclusion.
    CASE
        WHEN b.deathtime IS NOT NULL
         AND b.deathtime <= b.landmark_time
        THEN '01_death_by_L24'
        WHEN b.dischtime IS NOT NULL
         AND b.dischtime <= b.landmark_time
        THEN '02_hospital_discharge_by_L24'
        WHEN b.icu_outtime IS NOT NULL
         AND b.icu_outtime <= b.landmark_time
        THEN '03_icu_discharge_by_L24'
        ELSE '04_eligible_at_L24'
    END AS l24_reason_priority,

    -- This is a SINGLE, mutually exclusive reason across the entire flow.
    CASE
        WHEN s.art_bg_rows_n = 0
        THEN '01_no_strict_ART_record'
        WHEN s.art_complete_pair_rows_n = 0
        THEN '02_ART_record_but_no_complete_pair'
        WHEN COALESCE(p.meets_hypercapnic_acidosis, 0) = 0
        THEN '03_nearest_complete_ART_pair_not_acidotic'
        WHEN b.deathtime IS NOT NULL
         AND b.deathtime <= b.landmark_time
        THEN '04_death_by_L24'
        WHEN b.dischtime IS NOT NULL
         AND b.dischtime <= b.landmark_time
        THEN '05_hospital_discharge_by_L24'
        WHEN b.icu_outtime IS NOT NULL
         AND b.icu_outtime <= b.landmark_time
        THEN '06_icu_discharge_by_L24'
        ELSE '07_included_L24'
    END AS flow_status,

    CASE
        WHEN COALESCE(p.meets_hypercapnic_acidosis, 0) = 1
         AND (b.deathtime IS NULL OR b.deathtime > b.landmark_time)
         AND (b.dischtime IS NULL OR b.dischtime > b.landmark_time)
         AND (b.icu_outtime IS NULL OR b.icu_outtime > b.landmark_time)
        THEN 1 ELSE 0
    END::integer AS included_L24,

    CASE
        WHEN COALESCE(p.meets_hypercapnic_acidosis, 0) = 1
         AND (b.deathtime IS NULL OR b.deathtime > b.landmark_time)
         AND (b.dischtime IS NULL OR b.dischtime > b.landmark_time)
         AND (b.icu_outtime IS NULL OR b.icu_outtime > b.landmark_time)
        THEN CASE
            WHEN b.deathtime IS NOT NULL
             AND b.deathtime > b.landmark_time
             AND b.deathtime <= b.landmark_time + INTERVAL '28 day'
            THEN 1 ELSE 0
        END
        ELSE NULL
    END::integer AS death_28d_after_landmark
FROM tmp_mflow_index_stay AS b
INNER JOIN tmp_mflow_bg_summary AS s
    ON s.stay_id = b.stay_id
LEFT JOIN tmp_mflow_nearest_art_pair AS p
    ON p.stay_id = b.stay_id;

CREATE UNIQUE INDEX tmp_mflow_patient_audit_stay_pk
    ON tmp_mflow_patient_audit (stay_id);
CREATE UNIQUE INDEX tmp_mflow_patient_audit_subject_pk
    ON tmp_mflow_patient_audit (subject_id);
CREATE INDEX tmp_mflow_patient_audit_status_idx
    ON tmp_mflow_patient_audit (flow_status);
ANALYZE tmp_mflow_patient_audit;



-- ============================================================================
-- STEP 8. Build the upstream clinical cohort from the flow patient table.
-- Historical tmp_s3_* names and output fields are retained for R0 compatibility.
-- ============================================================================
DROP TABLE IF EXISTS pg_temp.tmp_s3_art_patient;
DROP TABLE IF EXISTS pg_temp.tmp_s3_vital_events;
DROP TABLE IF EXISTS pg_temp.tmp_s3_vital_summary;
DROP TABLE IF EXISTS pg_temp.tmp_s3_rr_last;
DROP TABLE IF EXISTS pg_temp.tmp_s3_gcs_events;
DROP TABLE IF EXISTS pg_temp.tmp_s3_gcs_last;
DROP TABLE IF EXISTS pg_temp.tmp_s3_chem_events;
DROP TABLE IF EXISTS pg_temp.tmp_s3_bun_last;
DROP TABLE IF EXISTS pg_temp.tmp_s3_cbc_events;
DROP TABLE IF EXISTS pg_temp.tmp_s3_hb_last;
DROP TABLE IF EXISTS pg_temp.tmp_s3_wbc_last;
DROP TABLE IF EXISTS pg_temp.tmp_s3_urine;
DROP TABLE IF EXISTS pg_temp.tmp_s3_vent_intervals;
DROP TABLE IF EXISTS pg_temp.tmp_s3_support;
DROP TABLE IF EXISTS pg_temp.tmp_s3_vaso_intervals;
DROP TABLE IF EXISTS pg_temp.tmp_s3_vasopressor;
DROP TABLE IF EXISTS pg_temp.tmp_s3_basic;

CREATE TEMP TABLE tmp_s3_basic
ON COMMIT PRESERVE ROWS AS
SELECT
    a.subject_id,
    a.hadm_id,
    a.stay_id,
    a.icu_intime,
    a.icu_outtime,
    a.admittime,
    a.dischtime,
    a.deathtime,
    a.hospital_expire_flag,
    p.gender,
    a.age,
    adm.race,
    adm.admission_type,
    adm.admission_location,
    adm.insurance,
    a.bg_window_start,
    a.bg_window_end AS early_window_end,
    a.icu_intime - INTERVAL '6 hour' AS laboratory_window_start,
    CASE WHEN a.deathtime IS NOT NULL
           AND a.deathtime >= a.icu_intime
           AND (a.icu_outtime IS NULL OR a.deathtime <= a.icu_outtime)
         THEN 1 ELSE 0 END::integer AS icu_mortality,
    COALESCE(a.hospital_expire_flag, 0)::integer AS hospital_mortality,
    EXTRACT(EPOCH FROM (a.icu_outtime - a.icu_intime)) / 86400.0
        AS icu_los_days,
    EXTRACT(EPOCH FROM (a.dischtime - a.admittime)) / 86400.0
        AS hospital_los_days
FROM tmp_mflow_patient_audit AS a
INNER JOIN mimiciv_hosp.admissions AS adm
    ON adm.hadm_id = a.hadm_id
LEFT JOIN mimiciv_hosp.patients AS p
    ON p.subject_id = a.subject_id;

CREATE UNIQUE INDEX tmp_s3_basic_stay_idx ON tmp_s3_basic (stay_id);
CREATE UNIQUE INDEX tmp_s3_basic_subject_idx ON tmp_s3_basic (subject_id);
ANALYZE tmp_s3_basic;

-- ============================================================================
-- STEP 9. Early vital signs from ICU admission through +6 h
-- ============================================================================
CREATE TEMP TABLE tmp_s3_vital_events
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    v.charttime,
    v.heart_rate,
    v.resp_rate,
    v.spo2
FROM tmp_s3_basic AS b
INNER JOIN mimiciv_derived.vitalsign AS v
    ON v.stay_id = b.stay_id
   AND v.charttime >= b.icu_intime
   AND v.charttime <= b.early_window_end
WHERE v.heart_rate IS NOT NULL
   OR v.resp_rate IS NOT NULL
   OR v.spo2 IS NOT NULL;

CREATE INDEX tmp_s3_vital_events_stay_time_idx
    ON tmp_s3_vital_events (stay_id, charttime);
ANALYZE tmp_s3_vital_events;

CREATE TEMP TABLE tmp_s3_vital_summary
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,

    PERCENTILE_CONT(0.5) WITHIN GROUP (
        ORDER BY v.heart_rate
    ) FILTER (
        WHERE v.heart_rate IS NOT NULL
    ) AS hr_median_0_6h,

    COUNT(v.heart_rate)::integer AS hr_n_0_6h,

    PERCENTILE_CONT(0.5) WITHIN GROUP (
        ORDER BY v.spo2
    ) FILTER (
        WHERE v.spo2 IS NOT NULL
    ) AS spo2_median_0_6h,

    COUNT(v.spo2)::integer AS spo2_n_0_6h,
    COUNT(v.resp_rate)::integer AS rr_n_0_6h
FROM tmp_s3_basic AS b
LEFT JOIN tmp_s3_vital_events AS v
    ON v.stay_id = b.stay_id
GROUP BY
    b.subject_id,
    b.stay_id,
    b.hadm_id;

CREATE UNIQUE INDEX tmp_s3_vital_summary_stay_idx
    ON tmp_s3_vital_summary (stay_id);
ANALYZE tmp_s3_vital_summary;

CREATE TEMP TABLE tmp_s3_rr_last
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (v.stay_id)
    v.subject_id,
    v.stay_id,
    v.hadm_id,
    v.resp_rate AS rr_last_0_6h,
    v.charttime AS rr_last_time_0_6h
FROM tmp_s3_vital_events AS v
WHERE v.resp_rate IS NOT NULL
ORDER BY
    v.stay_id,
    v.charttime DESC;

CREATE UNIQUE INDEX tmp_s3_rr_last_stay_idx
    ON tmp_s3_rr_last (stay_id);
ANALYZE tmp_s3_rr_last;

-- ============================================================================
-- STEP 10. Last complete valid GCS in ICU 0-6 h
--
--    Locked definition:
--      - Eye, verbal and motor components must share the same charttime.
--      - No carry-forward.
--      - No default value.
--      - Valid ranges:
--          Eye 1-4, verbal 1-5, motor 1-6.
-- ============================================================================
CREATE TEMP TABLE tmp_s3_gcs_events
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    ce.charttime,

    MAX(
        CASE
            WHEN ce.itemid = 220739
             AND ce.valuenum BETWEEN 1 AND 4
            THEN ce.valuenum
            ELSE NULL
        END
    ) AS gcs_eye,

    MAX(
        CASE
            WHEN ce.itemid = 223900
             AND ce.valuenum BETWEEN 1 AND 5
            THEN ce.valuenum
            ELSE NULL
        END
    ) AS gcs_verbal,

    MAX(
        CASE
            WHEN ce.itemid = 223901
             AND ce.valuenum BETWEEN 1 AND 6
            THEN ce.valuenum
            ELSE NULL
        END
    ) AS gcs_motor

FROM tmp_s3_basic AS b
INNER JOIN mimiciv_icu.chartevents AS ce
    ON ce.stay_id = b.stay_id
   AND ce.charttime >= b.icu_intime
   AND ce.charttime <= b.early_window_end
   AND ce.itemid IN (220739, 223900, 223901)
GROUP BY
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    ce.charttime;

CREATE INDEX tmp_s3_gcs_events_stay_time_idx
    ON tmp_s3_gcs_events (stay_id, charttime);
ANALYZE tmp_s3_gcs_events;

CREATE TEMP TABLE tmp_s3_gcs_last
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (g.stay_id)
    g.subject_id,
    g.stay_id,
    g.hadm_id,
    (g.gcs_eye + g.gcs_verbal + g.gcs_motor) AS gcs_last_complete_0_6h,
    g.gcs_eye AS gcs_eye_last_0_6h,
    g.gcs_verbal AS gcs_verbal_last_0_6h,
    g.gcs_motor AS gcs_motor_last_0_6h,
    g.charttime AS gcs_last_time_0_6h
FROM tmp_s3_gcs_events AS g
WHERE g.gcs_eye IS NOT NULL
  AND g.gcs_verbal IS NOT NULL
  AND g.gcs_motor IS NOT NULL
ORDER BY
    g.stay_id,
    g.charttime DESC;

CREATE UNIQUE INDEX tmp_s3_gcs_last_stay_idx
    ON tmp_s3_gcs_last (stay_id);
ANALYZE tmp_s3_gcs_last;

-- ============================================================================
-- STEP 11. Early laboratory values
--
--    Window:
--      ICU admission -6 h through ICU admission +6 h.
--
--    BUN is a core descriptive variable in Supplementary Table S2.
--    Hemoglobin and WBC are retained as optional descriptive variables.
-- ============================================================================
CREATE TEMP TABLE tmp_s3_chem_events
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    c.charttime,
    c.bun
FROM tmp_s3_basic AS b
INNER JOIN mimiciv_derived.chemistry AS c
    ON c.subject_id = b.subject_id
   AND c.hadm_id = b.hadm_id
   AND c.charttime >= b.laboratory_window_start
   AND c.charttime <= b.early_window_end
WHERE c.bun IS NOT NULL;

CREATE INDEX tmp_s3_chem_events_stay_time_idx
    ON tmp_s3_chem_events (stay_id, charttime);
ANALYZE tmp_s3_chem_events;

CREATE TEMP TABLE tmp_s3_bun_last
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (x.stay_id)
    x.subject_id,
    x.stay_id,
    x.hadm_id,
    x.bun AS bun_last_m6_to_p6h,
    x.charttime AS bun_last_time_m6_to_p6h,
    x.bun_n_m6_to_p6h
FROM (
    SELECT
        e.*,
        COUNT(*) OVER (
            PARTITION BY e.stay_id
        )::integer AS bun_n_m6_to_p6h
    FROM tmp_s3_chem_events AS e
) AS x
ORDER BY
    x.stay_id,
    x.charttime DESC;

CREATE UNIQUE INDEX tmp_s3_bun_last_stay_idx
    ON tmp_s3_bun_last (stay_id);
ANALYZE tmp_s3_bun_last;

CREATE TEMP TABLE tmp_s3_cbc_events
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    c.charttime,
    c.hemoglobin,
    c.wbc
FROM tmp_s3_basic AS b
INNER JOIN mimiciv_derived.complete_blood_count AS c
    ON c.subject_id = b.subject_id
   AND c.hadm_id = b.hadm_id
   AND c.charttime >= b.laboratory_window_start
   AND c.charttime <= b.early_window_end
WHERE c.hemoglobin IS NOT NULL
   OR c.wbc IS NOT NULL;

CREATE INDEX tmp_s3_cbc_events_stay_time_idx
    ON tmp_s3_cbc_events (stay_id, charttime);
ANALYZE tmp_s3_cbc_events;

CREATE TEMP TABLE tmp_s3_hb_last
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (x.stay_id)
    x.subject_id,
    x.stay_id,
    x.hadm_id,
    x.hemoglobin AS hemoglobin_last_m6_to_p6h,
    x.charttime AS hemoglobin_last_time_m6_to_p6h,
    x.hemoglobin_n_m6_to_p6h
FROM (
    SELECT
        e.*,
        COUNT(e.hemoglobin) OVER (
            PARTITION BY e.stay_id
        )::integer AS hemoglobin_n_m6_to_p6h
    FROM tmp_s3_cbc_events AS e
    WHERE e.hemoglobin IS NOT NULL
) AS x
ORDER BY
    x.stay_id,
    x.charttime DESC;

CREATE UNIQUE INDEX tmp_s3_hb_last_stay_idx
    ON tmp_s3_hb_last (stay_id);
ANALYZE tmp_s3_hb_last;

CREATE TEMP TABLE tmp_s3_wbc_last
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (x.stay_id)
    x.subject_id,
    x.stay_id,
    x.hadm_id,
    x.wbc AS wbc_last_m6_to_p6h,
    x.charttime AS wbc_last_time_m6_to_p6h,
    x.wbc_n_m6_to_p6h
FROM (
    SELECT
        e.*,
        COUNT(e.wbc) OVER (
            PARTITION BY e.stay_id
        )::integer AS wbc_n_m6_to_p6h
    FROM tmp_s3_cbc_events AS e
    WHERE e.wbc IS NOT NULL
) AS x
ORDER BY
    x.stay_id,
    x.charttime DESC;

CREATE UNIQUE INDEX tmp_s3_wbc_last_stay_idx
    ON tmp_s3_wbc_last (stay_id);
ANALYZE tmp_s3_wbc_last;

-- ============================================================================
-- STEP 12. Urine output from ICU admission through +6 h
--
--    No records remain NULL rather than being coded as zero.
-- ============================================================================
CREATE TEMP TABLE tmp_s3_urine
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    SUM(u.urineoutput) FILTER (
        WHERE u.urineoutput IS NOT NULL
    ) AS urine_output_total_0_6h,
    COUNT(u.urineoutput) FILTER (
        WHERE u.urineoutput IS NOT NULL
    )::integer AS urine_output_n_0_6h
FROM tmp_s3_basic AS b
LEFT JOIN mimiciv_derived.urine_output AS u
    ON u.stay_id = b.stay_id
   AND u.charttime >= b.icu_intime
   AND u.charttime <= b.early_window_end
GROUP BY
    b.subject_id,
    b.stay_id,
    b.hadm_id;

CREATE UNIQUE INDEX tmp_s3_urine_stay_idx
    ON tmp_s3_urine (stay_id);
ANALYZE tmp_s3_urine;

-- ============================================================================
-- STEP 13. Historical derived respiratory support during ICU 0-6 h
--
--     imv_status_6h:
--       An InvasiveVent interval spans exactly ICU +6 h.
--
--     niv_any_0_6h:
--       Any NonInvasiveVent interval overlaps ICU 0-6 h.
--
--     imv_any_0_6h_qc is retained for QC only. A zero flag indicates no
--     qualifying derived interval in this extraction, not verified absence
--     of treatment. Module 11 supplies the revised aggregate NIV counts.
-- ============================================================================
CREATE TEMP TABLE tmp_s3_vent_intervals
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    b.icu_intime,
    b.early_window_end,
    v.starttime,
    v.endtime,
    v.ventilation_status
FROM tmp_s3_basic AS b
INNER JOIN mimiciv_derived.ventilation AS v
    ON v.stay_id = b.stay_id
   AND v.starttime <= b.early_window_end
   AND COALESCE(
           v.endtime,
           b.early_window_end + INTERVAL '1 second'
       ) > b.icu_intime
WHERE v.ventilation_status IN (
    'InvasiveVent',
    'NonInvasiveVent',
    'Tracheostomy',
    'HFNC',
    'SupplementalOxygen',
    'None'
);

CREATE INDEX tmp_s3_vent_intervals_stay_time_idx
    ON tmp_s3_vent_intervals (stay_id, starttime, endtime);
ANALYZE tmp_s3_vent_intervals;

CREATE TEMP TABLE tmp_s3_support
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,

    MAX(
        CASE
            WHEN v.ventilation_status = 'InvasiveVent'
             AND v.starttime <= b.early_window_end
             AND COALESCE(
                     v.endtime,
                     b.early_window_end + INTERVAL '1 second'
                 ) > b.early_window_end
            THEN 1
            ELSE 0
        END
    )::integer AS imv_status_6h,

    MAX(
        CASE
            WHEN v.ventilation_status = 'InvasiveVent'
             AND v.starttime <= b.early_window_end
             AND COALESCE(
                     v.endtime,
                     b.early_window_end + INTERVAL '1 second'
                 ) > b.icu_intime
            THEN 1
            ELSE 0
        END
    )::integer AS imv_any_0_6h_qc,

    MAX(
        CASE
            WHEN v.ventilation_status = 'NonInvasiveVent'
             AND v.starttime <= b.early_window_end
             AND COALESCE(
                     v.endtime,
                     b.early_window_end + INTERVAL '1 second'
                 ) > b.icu_intime
            THEN 1
            ELSE 0
        END
    )::integer AS niv_any_0_6h,

    MAX(
        CASE
            WHEN v.ventilation_status = 'HFNC'
             AND v.starttime <= b.early_window_end
             AND COALESCE(
                     v.endtime,
                     b.early_window_end + INTERVAL '1 second'
                 ) > b.icu_intime
            THEN 1
            ELSE 0
        END
    )::integer AS hfnc_any_0_6h_qc,

    MAX(
        CASE
            WHEN v.ventilation_status = 'Tracheostomy'
             AND v.starttime <= b.early_window_end
             AND COALESCE(
                     v.endtime,
                     b.early_window_end + INTERVAL '1 second'
                 ) > b.early_window_end
            THEN 1
            ELSE 0
        END
    )::integer AS tracheostomy_status_6h_qc

FROM tmp_s3_basic AS b
LEFT JOIN tmp_s3_vent_intervals AS v
    ON v.stay_id = b.stay_id
GROUP BY
    b.subject_id,
    b.stay_id,
    b.hadm_id;

CREATE UNIQUE INDEX tmp_s3_support_stay_idx
    ON tmp_s3_support (stay_id);
ANALYZE tmp_s3_support;

-- ============================================================================
-- STEP 14. Historical derived vasopressor evidence during ICU 0-6 h
--
--     Included:
--       dopamine, epinephrine, norepinephrine, phenylephrine, vasopressin.
--     Excluded:
--       dobutamine and milrinone. The historical flag is retained for QC;
--       module 11 supplies the revised aggregate vasopressor counts.
-- ============================================================================
CREATE TEMP TABLE tmp_s3_vaso_intervals
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    va.starttime,
    va.endtime,
    va.dopamine,
    va.epinephrine,
    va.norepinephrine,
    va.phenylephrine,
    va.vasopressin
FROM tmp_s3_basic AS b
INNER JOIN mimiciv_derived.vasoactive_agent AS va
    ON va.stay_id = b.stay_id
   AND va.starttime <= b.early_window_end
   AND COALESCE(
           va.endtime,
           b.early_window_end + INTERVAL '1 second'
       ) > b.icu_intime
WHERE
       COALESCE(va.dopamine, 0) > 0
    OR COALESCE(va.epinephrine, 0) > 0
    OR COALESCE(va.norepinephrine, 0) > 0
    OR COALESCE(va.phenylephrine, 0) > 0
    OR COALESCE(va.vasopressin, 0) > 0;

CREATE INDEX tmp_s3_vaso_intervals_stay_time_idx
    ON tmp_s3_vaso_intervals (stay_id, starttime, endtime);
ANALYZE tmp_s3_vaso_intervals;

CREATE TEMP TABLE tmp_s3_vasopressor
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,

    CASE
        WHEN COUNT(v.stay_id) > 0 THEN 1
        ELSE 0
    END::integer AS vasopressor_any_0_6h,

    MAX(
        CASE WHEN COALESCE(v.dopamine, 0) > 0
             THEN 1 ELSE 0 END
    )::integer AS dopamine_any_0_6h_qc,

    MAX(
        CASE WHEN COALESCE(v.epinephrine, 0) > 0
             THEN 1 ELSE 0 END
    )::integer AS epinephrine_any_0_6h_qc,

    MAX(
        CASE WHEN COALESCE(v.norepinephrine, 0) > 0
             THEN 1 ELSE 0 END
    )::integer AS norepinephrine_any_0_6h_qc,

    MAX(
        CASE WHEN COALESCE(v.phenylephrine, 0) > 0
             THEN 1 ELSE 0 END
    )::integer AS phenylephrine_any_0_6h_qc,

    MAX(
        CASE WHEN COALESCE(v.vasopressin, 0) > 0
             THEN 1 ELSE 0 END
    )::integer AS vasopressin_any_0_6h_qc

FROM tmp_s3_basic AS b
LEFT JOIN tmp_s3_vaso_intervals AS v
    ON v.stay_id = b.stay_id
GROUP BY
    b.subject_id,
    b.stay_id,
    b.hadm_id;

CREATE UNIQUE INDEX tmp_s3_vasopressor_stay_idx
    ON tmp_s3_vasopressor (stay_id);
ANALYZE tmp_s3_vasopressor;



-- ============================================================================
-- STEP 15. Upstream patient-level export with the historical ART. grouping.
-- ============================================================================
CREATE TEMP TABLE tmp_s3_art_patient
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.hadm_id,
    b.stay_id,
    24::integer AS landmark_hour_for_audit_only,
    a.any_strict_art_bg_available::integer,
    CASE WHEN a.any_strict_art_bg_available = 1 THEN 'With ART.'
         ELSE 'Without ART.' END AS art_availability_group,
    a.any_bg_record_available,
    a.complete_strict_art_pair_available,
    a.all_bg_rows_n,
    a.art_bg_rows_n,
    a.nonart_or_unknown_bg_rows_n,
    a.art_complete_pair_rows_n,
    a.art_ph_only_rows_n,
    a.art_pco2_only_rows_n,
    a.nonart_or_unknown_complete_pair_rows_n,
    a.any_art_acidotic_pair_rows_n,
    a.selected_art_pair_has_acidosis,
    a.included_L24,
    a.flow_status,
    b.age,
    b.gender,
    CASE WHEN UPPER(BTRIM(b.gender)) = 'F' THEN 1
         WHEN UPPER(BTRIM(b.gender)) = 'M' THEN 0
         ELSE NULL END::integer AS female,
    b.race,
    b.admission_type,
    b.admission_location,
    b.insurance,
    b.icu_intime,
    b.icu_outtime,
    b.admittime,
    b.dischtime,
    b.deathtime,
    vit.hr_median_0_6h,
    rr.rr_last_0_6h,
    vit.spo2_median_0_6h,
    gcs.gcs_last_complete_0_6h,
    bun.bun_last_m6_to_p6h,
    COALESCE(sup.imv_status_6h, 0)::integer AS imv_status_6h,
    COALESCE(sup.niv_any_0_6h, 0)::integer AS niv_any_0_6h,
    COALESCE(vaso.vasopressor_any_0_6h, 0)::integer AS vasopressor_any_0_6h,
    b.icu_mortality,
    b.hospital_mortality,
    b.icu_los_days,
    b.hospital_los_days,
    hb.hemoglobin_last_m6_to_p6h,
    wbc.wbc_last_m6_to_p6h,
    urine.urine_output_total_0_6h,
    vit.hr_n_0_6h,
    vit.rr_n_0_6h,
    vit.spo2_n_0_6h,
    gcs.gcs_last_time_0_6h,
    bun.bun_n_m6_to_p6h,
    hb.hemoglobin_n_m6_to_p6h,
    wbc.wbc_n_m6_to_p6h,
    urine.urine_output_n_0_6h,
    COALESCE(sup.imv_any_0_6h_qc, 0)::integer AS imv_any_0_6h_qc,
    COALESCE(sup.hfnc_any_0_6h_qc, 0)::integer AS hfnc_any_0_6h_qc,
    COALESCE(sup.tracheostomy_status_6h_qc, 0)::integer
        AS tracheostomy_status_6h_qc,
    (vit.hr_median_0_6h IS NULL)::integer AS hr_missing,
    (rr.rr_last_0_6h IS NULL)::integer AS rr_missing,
    (vit.spo2_median_0_6h IS NULL)::integer AS spo2_missing,
    (gcs.gcs_last_complete_0_6h IS NULL)::integer AS gcs_missing,
    (bun.bun_last_m6_to_p6h IS NULL)::integer AS bun_missing,
    ((vit.hr_median_0_6h IS NULL)::integer
      + (rr.rr_last_0_6h IS NULL)::integer
      + (vit.spo2_median_0_6h IS NULL)::integer
      + (gcs.gcs_last_complete_0_6h IS NULL)::integer
      + (bun.bun_last_m6_to_p6h IS NULL)::integer)::integer
        AS core_variable_missing_n,
    CASE WHEN vit.hr_median_0_6h IS NULL
           OR rr.rr_last_0_6h IS NULL
           OR vit.spo2_median_0_6h IS NULL
           OR gcs.gcs_last_complete_0_6h IS NULL
           OR bun.bun_last_m6_to_p6h IS NULL
         THEN 1 ELSE 0 END::integer AS any_core_variable_missing
FROM tmp_s3_basic AS b
INNER JOIN tmp_mflow_patient_audit AS a
    ON a.stay_id = b.stay_id
LEFT JOIN tmp_s3_vital_summary AS vit ON vit.stay_id = b.stay_id
LEFT JOIN tmp_s3_rr_last AS rr ON rr.stay_id = b.stay_id
LEFT JOIN tmp_s3_gcs_last AS gcs ON gcs.stay_id = b.stay_id
LEFT JOIN tmp_s3_bun_last AS bun ON bun.stay_id = b.stay_id
LEFT JOIN tmp_s3_hb_last AS hb ON hb.stay_id = b.stay_id
LEFT JOIN tmp_s3_wbc_last AS wbc ON wbc.stay_id = b.stay_id
LEFT JOIN tmp_s3_urine AS urine ON urine.stay_id = b.stay_id
LEFT JOIN tmp_s3_support AS sup ON sup.stay_id = b.stay_id
LEFT JOIN tmp_s3_vasopressor AS vaso ON vaso.stay_id = b.stay_id;

CREATE UNIQUE INDEX tmp_s3_art_patient_stay_pk
    ON tmp_s3_art_patient(stay_id);
CREATE UNIQUE INDEX tmp_s3_art_patient_subject_pk
    ON tmp_s3_art_patient(subject_id);
ANALYZE tmp_s3_art_patient;

-- STEP 16. Historical study-snapshot assertions.
-- A discrepancy raises an exception; stop execution and investigate.
DO $qc_s3$
DECLARE
    n_all bigint;
    n_art bigint;
    n_no_art bigint;
    n_paired_art bigint;
    n_final_l24 bigint;
BEGIN
    SELECT COUNT(*),
           COUNT(*) FILTER (WHERE any_strict_art_bg_available = 1),
           COUNT(*) FILTER (WHERE any_strict_art_bg_available = 0),
           COUNT(*) FILTER (WHERE complete_strict_art_pair_available = 1),
           COUNT(*) FILTER (WHERE included_L24 = 1)
    INTO n_all, n_art, n_no_art, n_paired_art, n_final_l24
    FROM tmp_s3_art_patient;
    RAISE NOTICE 'ART S3 patient extract: total=%, ART.=%, no ART.=%',
        n_all, n_art, n_no_art;
    IF n_all <> 9111 OR n_art <> 3835 OR n_no_art <> 5276 THEN
        RAISE EXCEPTION
            'ART availability S3 N mismatch: % total, % ART., % no ART.; expected 9111/3835/5276. Export aborted.',
            n_all, n_art, n_no_art;
    END IF;
    IF n_paired_art <> 3835 OR n_final_l24 <> 1009 THEN
        RAISE EXCEPTION
            'ART selection audit mismatch: complete paired ART=% (expected 3835), L24=% (expected 1009).',
            n_paired_art, n_final_l24;
    END IF;
END
$qc_s3$;

-- STEP 17. Main export: export ALL rows (not just the first 1000).
-- Suggested name: MIMIC-06.csv (or MIMIC-06.xlsx).
SELECT * FROM tmp_s3_art_patient ORDER BY subject_id, stay_id;

-- QC optional, execute later in SAME session:
-- SELECT any_strict_art_bg_available, COUNT(*) n
-- FROM tmp_s3_art_patient GROUP BY 1 ORDER BY 1 DESC;
-- SELECT COUNT(*) AS n, COUNT(DISTINCT stay_id) AS n_unique_stays,
--        COUNT(DISTINCT subject_id) AS n_unique_patients
-- FROM tmp_s3_art_patient;
-- ============================================================================
-- Additional optional QC (run in the same session after a successful export):
-- SELECT
--     COUNT(*) AS n_index,
--     COUNT(*) FILTER (WHERE any_strict_art_bg_available = 1) AS n_any_art,
--     COUNT(*) FILTER (WHERE complete_strict_art_pair_available = 1) AS n_complete_art_pair,
--     COUNT(*) FILTER (
--         WHERE any_strict_art_bg_available IS DISTINCT FROM complete_strict_art_pair_available
--     ) AS n_group_disagreement,
--     COUNT(*) FILTER (WHERE included_l24 = 1) AS n_landmark
-- FROM tmp_s3_art_patient;
-- Expected snapshot: 9111, 3835, 3835, 0, 1009.
-- Check final landmark keys and death count against the local module 01 export.
-- SELECT COUNT(*) FILTER (WHERE included_l24 = 1) AS n_landmark,
--        SUM(death_28d_after_landmark) AS n_28d_deaths
-- FROM tmp_mflow_patient_audit;
-- Expected snapshot: 1009 and 201; no counts are imposed by this optional QC.
