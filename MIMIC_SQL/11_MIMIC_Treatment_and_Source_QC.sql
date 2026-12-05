-- ============================================================================
-- 11_MIMIC_Treatment_and_Source_QC.sql
-- Public-release SQL for MIMIC-IV v3.1 (PostgreSQL)
--
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis:
-- a paired landmark analysis with external validation.
--
-- PURPOSE
--   Integrated source/QC extraction used during revision for:
--     * respiratory-support trajectories and source checks (NIV/IMV);
--     * vasopressor source checks;
--     * selected sedative/opioid infusion evidence around GCS assessment;
--     * blood lactate availability; and
--     * the upstream paired-blood-gas availability analysis used for
--       Supplementary Table S2.
--
-- IMPORTANT ANALYTIC ROLE
--   This file does NOT redefine the primary model predictors. The primary GCS
--   and IMV definitions reproduce the original extraction and are cross-checked
--   here. Revised NIV and vasopressor variables are descriptive/source-QC
--   variables and are not primary model predictors. Lactate and medication
--   exposure variables are also descriptive/QC variables.
--
-- EXECUTION
--   Run the entire script in one PostgreSQL session. It is standalone and does
--   not depend on temporary tables created by SQL files 01-10. The final SELECT
--   returns one row per common 24-h landmark stay (expected N = 1,009).
--
-- EXPORT
--   Suggested local filename: MIMIC-E.xlsx or MIMIC-E.csv. The current R0 schema
--   expects the integrated export with 502 unique columns. Aggregate S2 fields
--   are repeated on every patient row; read them once and NEVER sum them down
--   the exported rows.
--
-- KEY QC TARGETS FROM THE LOCKED REVISION WORKFLOW
--   Landmark cohort: 1,009; primary deaths: 201.
--   Legacy NIV 0-6 h: 36; revised documented NIV evidence 0-6 h: 136.
--   Legacy/revised documented vasopressor evidence 0-6 h: 439 / 439.
--   IMV at 12 h / 24 h: 503 / 382.
--   Observed GCS at 12 h / 24 h: 1,003 / 1,006.
--   Lactate available by 12 h / 24 h: 914 / 939.
--   S2 index cohort: 9,111; paired arterial blood gas available: 3,835;
--   without paired arterial blood gas: 5,276.
--
-- INTERPRETATION CAUTIONS
--   Documentation-based treatment evidence is not a clinical gold standard and
--   absence of a qualifying record does not establish absence of treatment.
--   Retrospective derived intervals and charted times do not establish real-time
--   availability. Sedative infusion evidence is limited to the specified agents
--   and does not measure sedation depth or comprehensively capture exposure.
--
-- DATA PRIVACY
--   Do not publish patient-level query outputs, intermediate extracts, database
--   credentials, or local connection information. Only SQL/R code and aggregate
--   non-identifying results should be included in the public repository.
-- ============================================================================

-- ============================================================================
-- MIMIC-E FINAL INTEGRATED | MIMIC-IV v3.1 | PostgreSQL
-- Run this entire file in ONE independent Decision Chain task.
-- Supersedes the three provided MIMIC-E-v2, NIV source QC (E1) and IMV QC (E2)
-- scripts. Shared cohort and E GCS steps kept verbatim; original three audit
-- bodies preserved. S2 upstream (9111 expected stays) added in this version.
-- Expected landmark N=1009; derived NIV 0-6h=36; raw NIV core 0-6h=136;
-- upstream exact NIV 0-6h=57; derived pressors 0-6h=439;
-- original IMV 12h=503, 24h=382. GCS available 1003/1006.
-- S2 expected any ART. groups 3835/5276 (paired counts audited separately).
-- The local concept generation version is not verified. Retrospective records
-- cannot certify real-time availability or establish a clinical gold standard.
-- The historical medication mapping includes 227210 (local chartevents, not
-- inputevents); prior QC 7/8 matches. Its noninfusion-only status is preserved;
-- it cannot establish continuous sedation and no complete sedation capture is
-- claimed. Do not reinterpret it as a failed infusion mapping.
-- ============================================================================

-- ============================================================================
-- MIMIC-E-v2 FINAL: Respiratory support trajectory, vasopressors, GCS-time sedative/
-- opioid exposure and lactate availability | MIMIC-IV v3.1 | PostgreSQL
-- R2.1 / R2.4 / R2.8 / R2.11. STANDALONE: execute the ENTIRE file as ONE
-- Decision Chain task. No dependency on any earlier task or its temp tables.
-- Original MIMIC-03 Steps 1-8 copied verbatim (cohort and GCS selection).
-- Original MIMIC-02 interval conventions reproduced for IMV, NIV and pressors.
-- One output row per original common 24h landmark stay (expected N=1009).
-- Do NOT filter eligibility by the newly extracted variables.
--
--
-- V2 source cross-checks (QC only; original derived definitions unchanged):
-- (1) direct CHARTEVENTS respiratory device/mode documentation;
-- (2) upstream OXYGEN_DELIVERY / VENTILATOR_SETTING concepts, including
--     competing higher-priority tracheostomy/IMV evidence;
-- (3) presence/coverage in the original VENTILATION intervals.
-- Raw core NIV evidence: normalized BiPAP/CPAP mask (226732) or Hamilton
-- DuoPaP/NIV/NIV-ST (229314). Additional explicit NIV-like mode/type
-- labels and positive BiPAP oxygen flow are separate candidate signals,
-- not added to the core or original model definitions. A point record
-- does not establish duration or ongoing NIV. The public ventilation
-- concept prioritizes tracheostomy/IMV and discards single-time events.
-- Upstream classification is a same-time QC of the published rule, not
-- a reproduction of the full interval-building algorithm. Local concept
-- versions may differ. Closed endpoint interval membership is used ONLY
-- for evidence-point coverage QC, never for the original ongoing status.
-- All source comparisons are within the ICU-linked charttime window
-- [ICU admission, cutoff], not an audit of pre-ICU care or all records.
-- V2 also checks the five original pressors against fixed INPUTEVENTS IDs;
-- positive recorded rates and stricter valid-infusion proxies are separate.
-- No rate conversion or dose comparison, no replacement of original flags.
-- These source checks are not independent clinical adjudication.
-- Public concept references (accessed 2026-11-29; local version to verify):
-- https://github.com/MIT-LCP/mimic-code/blob/main/mimic-iv/concepts_postgres/treatment/ventilation.sql
-- https://github.com/MIT-LCP/mimic-code/blob/main/mimic-iv/concepts_postgres/measurement/oxygen_delivery.sql
-- https://github.com/MIT-LCP/mimic-code/blob/main/mimic-iv/concepts_postgres/measurement/ventilator_setting.sql
-- https://github.com/MIT-LCP/mimic-code/tree/main/mimic-iv/concepts_postgres/medication
--
-- Ventilation / pressors: start <= cutoff < end; NULL end treated as open
-- through the relevant cutoff, as in original MIMIC-02. For any exposure in
-- [ICU admission, cutoff], retain intervals starting at/before cutoff and
-- ending strictly after admission. Time fields clipped to the window, not
-- claimed to be true treatment initiation/discontinuation times.
-- NIV-to-IMV is an ordered *documented* sequence: a completed positive-
-- duration NIV interval overlapping the ICU window, followed by a later
-- IMV start within that window; NIV end <= IMV start. This does not prove
-- immediate escalation, failed NIV, or absence of previous IMV.
--
-- Sedation: selected propofol, dexmedetomidine, midazolam and fentanyl
-- INPUTEVENTS only. Fentanyl is an opioid analgesic, not grouped as a
-- sedative alone. Candidate IDs audited against the local d_items dictionary.
-- Infusion proxy: positive recorded rate, valid duration > 1 minute,
-- not explicit bolus/push or intubation-only item; exclude rewritten/flushed/
-- cancelled records. No dose conversion. Other positive administrations
-- retained as non-infusion QC, not counted as continuous infusions.
-- GCS-time exposure is evaluated at the ORIGINAL selected charttime; also
-- any infusion overlapping preceding 2 h (clipped at ICU admission).
-- Missing GCS -> NULL exposure-at-GCS flags, never recoded to zero.
-- Negative flags mean no qualifying record, not confirmed no drug exposure.
-- Not a comprehensive sedation assessment (no eMAR, other agents, or depth).
--
-- Lactate: LABEVENTS item 50813 (blood lactate), same subject/hadm, charttime
-- from ICU -6h to each cutoff, consistent with original BUN lookback.
-- Include positive finite mmol/L values; retain unit/invalid-value counts and
-- >30 mmol/L QC without truncating plausible high values. No ART restriction.
-- Latest valid result, deterministic tie by labevent_id. No imputation.
-- These are additional descriptive/QC/candidate variables, NOT new primary
-- predictors. Clinical charttime is not guaranteed real-time availability.
-- References: original MIMIC-02/03; https://mimic.mit.edu/docs/iv/modules/icu/inputevents.html
-- https://github.com/MIT-LCP/mimic-code/blob/main/mimic-iv/concepts_postgres/measurement/bg.sql
-- https://github.com/MIT-LCP/aline-mimic-iii/blob/master/extras/anaesthesia.sql
-- Dexmedetomidine both 225150 and 229420: local dictionary QC; see also
-- https://github.com/MIT-LCP/mimic-code/issues/2172 (community report, not official algorithm).
-- ============================================================================

-- Optional session settings
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';

-- STEP 0. Drop only temporary tables belonging to this task.
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_integrated_final;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_s2_summary;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_s2_patient;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_s2_index;
DROP TABLE IF EXISTS pg_temp.tmp_nivqc_final;
DROP TABLE IF EXISTS pg_temp.tmp_nivqc_time;
DROP TABLE IF EXISTS pg_temp.tmp_nivqc_chart;
DROP TABLE IF EXISTS pg_temp.tmp_imvqc_final;
DROP TABLE IF EXISTS pg_temp.tmp_imvqc_window;
DROP TABLE IF EXISTS pg_temp.tmp_imvqc_raw;
DROP TABLE IF EXISTS pg_temp.tmp_imvqc_upstream;
DROP TABLE IF EXISTS pg_temp.tmp_imvqc_vent;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_final;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_source_qc;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_niv_source;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_raw_vaso;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_source_map;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_by_cutoff;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_lactate;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_med;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_med_map;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_vaso;
DROP TABLE IF EXISTS pg_temp.tmp_mimic_e_vent;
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


-- ============================================================================
-- STEP 9. Original respiratory-support and vasopressor interval definitions.
-- Restrict to eligible stays before reading large source tables.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_vent ON COMMIT PRESERVE ROWS AS
SELECT c.stay_id, v.starttime, v.endtime, v.ventilation_status
FROM tmp_gcs24_cohort AS c
JOIN mimiciv_derived.ventilation AS v
  ON v.stay_id = c.stay_id
 AND v.starttime <= c.landmark_time_24h
 AND COALESCE(v.endtime, c.landmark_time_24h + INTERVAL '1 second') > c.icu_intime
WHERE v.ventilation_status IN (
    'InvasiveVent', 'NonInvasiveVent', 'Tracheostomy',
    'HFNC', 'SupplementalOxygen', 'None'
);
CREATE INDEX tmp_mimic_e_vent_idx ON tmp_mimic_e_vent (stay_id, starttime, endtime);
ANALYZE tmp_mimic_e_vent;

CREATE TEMP TABLE tmp_mimic_e_vaso ON COMMIT PRESERVE ROWS AS
SELECT c.stay_id, v.starttime, v.endtime,
       v.dopamine, v.epinephrine, v.norepinephrine, v.phenylephrine, v.vasopressin
FROM tmp_gcs24_cohort AS c
JOIN mimiciv_derived.vasoactive_agent AS v
  ON v.stay_id = c.stay_id
 AND v.starttime <= c.landmark_time_24h
 AND COALESCE(v.endtime, c.landmark_time_24h + INTERVAL '1 second') > c.icu_intime
WHERE COALESCE(v.dopamine,0) > 0 OR COALESCE(v.epinephrine,0) > 0
   OR COALESCE(v.norepinephrine,0) > 0 OR COALESCE(v.phenylephrine,0) > 0
   OR COALESCE(v.vasopressin,0) > 0;
CREATE INDEX tmp_mimic_e_vaso_idx ON tmp_mimic_e_vaso (stay_id, starttime, endtime);
ANALYZE tmp_mimic_e_vaso;

-- ============================================================================
-- STEP 10. Fixed medication dictionary, locally auditable.
-- Include concentrate and both dexmedetomidine IDs; explicit push/intubation
-- items are retained for non-infusion administration QC only.
-- No matching by free-text in patient events; mapping is fixed in advance.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_med_map ON COMMIT PRESERVE ROWS AS
SELECT m.itemid, m.drug, m.explicit_noninfusion,
       d.label AS local_label, d.linksto AS local_linksto,
       CASE WHEN d.itemid IS NOT NULL AND LOWER(d.linksto) = 'inputevents'
                 AND LOWER(d.label) LIKE m.label_pattern
            THEN 1 ELSE 0 END::integer AS dictionary_match
FROM (VALUES
    (222168, 'propofol',        0, '%propofol%'),
    (227210, 'propofol',        1, '%propofol%'),
    (225150, 'dexmedetomidine', 0, '%dexmedetomidine%'),
    (229420, 'dexmedetomidine', 0, '%dexmedetomidine%'),
    (221668, 'midazolam',       0, '%midazolam%'),
    (221744, 'fentanyl',        0, '%fentanyl%'),
    (225942, 'fentanyl',        0, '%fentanyl%'),
    (225972, 'fentanyl',        1, '%fentanyl%')
) AS m(itemid, drug, explicit_noninfusion, label_pattern)
LEFT JOIN mimiciv_icu.d_items AS d ON d.itemid = m.itemid;
CREATE UNIQUE INDEX tmp_mimic_e_med_map_idx ON tmp_mimic_e_med_map (itemid);

-- Keep candidate rows even if the local dictionary QC fails; flag rather
-- than silently dropping an entire drug. Resolve map errors before analysis.
CREATE TEMP TABLE tmp_mimic_e_med ON COMMIT PRESERVE ROWS AS
WITH candidate AS (
    SELECT c.stay_id, ie.itemid, m.drug, m.explicit_noninfusion,
           ie.starttime, ie.endtime, ie.rate, ie.amount,
           ie.rateuom, ie.amountuom, ie.ordercategorydescription,
           ie.statusdescription,
           CASE WHEN LOWER(BTRIM(COALESCE(ie.statusdescription,''))) IN
                     ('rewritten','flushed','cancelled','canceled')
                THEN 0 ELSE 1 END AS valid_status
    FROM tmp_gcs24_cohort AS c
    JOIN mimiciv_icu.inputevents AS ie
      ON ie.stay_id = c.stay_id
     AND ie.subject_id = c.subject_id AND ie.hadm_id = c.hadm_id
     AND ie.starttime <= c.landmark_time_24h
     AND (ie.starttime >= c.icu_intime OR ie.endtime > c.icu_intime)
    JOIN tmp_mimic_e_med_map AS m ON m.itemid = ie.itemid
)
SELECT *,
    CASE WHEN valid_status = 1 AND explicit_noninfusion = 0
           AND rate > 0 AND rate < 'Infinity'::double precision
           AND endtime > starttime + INTERVAL '1 minute'
           AND LOWER(COALESCE(ordercategorydescription,'')) NOT LIKE '%bolus%'
           AND LOWER(COALESCE(ordercategorydescription,'')) NOT LIKE '%push%'
         THEN 1 ELSE 0 END::integer AS infusion_proxy,
    CASE WHEN valid_status = 1
           AND ((amount > 0 AND amount < 'Infinity'::double precision)
                OR (rate > 0 AND rate < 'Infinity'::double precision))
         THEN 1 ELSE 0 END::integer AS positive_admin_record
FROM candidate;
CREATE INDEX tmp_mimic_e_med_idx ON tmp_mimic_e_med (stay_id, starttime, endtime);
ANALYZE tmp_mimic_e_med;

-- ============================================================================
-- STEP 11. Raw blood lactate availability (item 50813, mmol/L).
-- A record with absent/unrecognized units is retained for QC, not converted.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_lactate ON COMMIT PRESERVE ROWS AS
SELECT c.stay_id, le.labevent_id, le.charttime, le.valuenum, le.valueuom,
       CASE WHEN LOWER(REPLACE(BTRIM(COALESCE(le.valueuom,'')), ' ', '')) = 'mmol/l'
            THEN 1 ELSE 0 END::integer AS valid_unit,
       CASE WHEN le.valuenum > 0 AND le.valuenum < 'Infinity'::double precision
                 AND LOWER(REPLACE(BTRIM(COALESCE(le.valueuom,'')), ' ', '')) = 'mmol/l'
            THEN 1 ELSE 0 END::integer AS valid_lactate
FROM tmp_gcs24_cohort AS c
JOIN mimiciv_hosp.labevents AS le
  ON le.subject_id = c.subject_id AND le.hadm_id = c.hadm_id
 AND le.itemid = 50813
 AND le.charttime >= c.icu_intime - INTERVAL '6 hours'
 AND le.charttime <= c.landmark_time_24h;
CREATE INDEX tmp_mimic_e_lactate_idx ON tmp_mimic_e_lactate (stay_id, charttime DESC, labevent_id DESC);
ANALYZE tmp_mimic_e_lactate;

-- ============================================================================
-- STEP 12. One row per stay per cutoff (6h, 12h, 24h).
-- For 6h, GCS-specific fields are NULL (not an original model time point).
-- LATERAL aggregates always return one row even if there are no events.
-- All window-specific features use only records starting by that cutoff.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_by_cutoff ON COMMIT PRESERVE ROWS AS
WITH cutoffs AS (
    SELECT c.stay_id, c.icu_intime, t.h,
           c.icu_intime + t.h * INTERVAL '1 hour' AS cutoff,
           CASE t.h WHEN 12 THEN g.gcs_last_time_12h
                    WHEN 24 THEN g.gcs_last_time_24h END AS gcs_time
    FROM tmp_gcs24_cohort AS c
    JOIN tmp_gcs24_final AS g ON g.stay_id = c.stay_id
    CROSS JOIN (VALUES (6), (12), (24)) AS t(h)
)
SELECT c.stay_id, c.h, c.cutoff, c.gcs_time,
       v.*, tr.*, va.*, m.*, l.*, ll.lactate_last, ll.lactate_last_time
FROM cutoffs AS c
LEFT JOIN LATERAL (
    SELECT
        (COUNT(*) FILTER (WHERE e.ventilation_status = 'NonInvasiveVent') > 0)::integer AS niv_any,
        COUNT(*) FILTER (WHERE e.ventilation_status = 'NonInvasiveVent')::integer AS niv_interval_n,
        (COUNT(*) FILTER (WHERE e.ventilation_status = 'NonInvasiveVent' AND COALESCE(e.endtime, c.cutoff + INTERVAL '1 second') > c.cutoff) > 0)::integer AS niv_status,
        MIN(GREATEST(e.starttime,c.icu_intime)) FILTER (WHERE e.ventilation_status = 'NonInvasiveVent') AS niv_first_time,
        MAX(LEAST(COALESCE(e.endtime,c.cutoff),c.cutoff)) FILTER (WHERE e.ventilation_status = 'NonInvasiveVent') AS niv_last_time,
        (COUNT(*) FILTER (WHERE e.ventilation_status = 'InvasiveVent') > 0)::integer AS imv_any,
        COUNT(*) FILTER (WHERE e.ventilation_status = 'InvasiveVent')::integer AS imv_interval_n,
        (COUNT(*) FILTER (WHERE e.ventilation_status = 'InvasiveVent' AND COALESCE(e.endtime, c.cutoff + INTERVAL '1 second') > c.cutoff) > 0)::integer AS imv_status,
        MIN(GREATEST(e.starttime,c.icu_intime)) FILTER (WHERE e.ventilation_status = 'InvasiveVent') AS imv_first_time,
        MAX(LEAST(COALESCE(e.endtime,c.cutoff),c.cutoff)) FILTER (WHERE e.ventilation_status = 'InvasiveVent') AS imv_last_time,
        COUNT(*)::integer AS vent_interval_n,
        COUNT(*) FILTER (WHERE e.endtime IS NULL)::integer AS vent_null_end_n,
        COUNT(*) FILTER (WHERE e.endtime <= e.starttime)::integer AS vent_nonpositive_duration_n,
        STRING_AGG(DISTINCT e.ventilation_status, ' | ' ORDER BY e.ventilation_status) FILTER (WHERE COALESCE(e.endtime,c.cutoff + INTERVAL '1 second') > c.cutoff) AS vent_status_list
    FROM tmp_mimic_e_vent AS e
    WHERE e.stay_id = c.stay_id AND e.starttime <= c.cutoff
      AND COALESCE(e.endtime,c.cutoff + INTERVAL '1 second') > c.icu_intime
) AS v ON TRUE
LEFT JOIN LATERAL (
    SELECT (COUNT(*) > 0)::integer AS niv_to_imv_documented,
           MIN(i.starttime) AS niv_to_imv_first_imv_start
    FROM tmp_mimic_e_vent AS i
    WHERE i.stay_id = c.stay_id AND i.ventilation_status = 'InvasiveVent'
      AND i.starttime BETWEEN c.icu_intime AND c.cutoff
      AND (i.endtime IS NULL OR i.endtime > i.starttime)
      AND EXISTS (
          SELECT 1 FROM tmp_mimic_e_vent AS n
          WHERE n.stay_id = c.stay_id AND n.ventilation_status = 'NonInvasiveVent'
            AND n.starttime < i.starttime AND n.endtime > c.icu_intime
            AND n.endtime > n.starttime AND n.endtime <= i.starttime
      )
) AS tr ON TRUE
LEFT JOIN LATERAL (
    SELECT (COUNT(*) > 0)::integer AS vasopressor_any,
           COUNT(*)::integer AS vasopressor_interval_n,
           (COUNT(*) FILTER (WHERE COALESCE(e.endtime,c.cutoff + INTERVAL '1 second') > c.cutoff) > 0)::integer AS vasopressor_status,
           MIN(GREATEST(e.starttime,c.icu_intime)) AS vasopressor_first_time,
           MAX(LEAST(COALESCE(e.endtime,c.cutoff),c.cutoff)) AS vasopressor_last_time,
           COUNT(*) FILTER (WHERE e.endtime IS NULL)::integer AS vasopressor_null_end_n,
           COUNT(*) FILTER (WHERE e.endtime <= e.starttime)::integer AS vasopressor_nonpositive_duration_n,
           (COUNT(*) FILTER (WHERE COALESCE(e.dopamine,0) > 0) > 0)::integer AS dopamine_any,
           (COUNT(*) FILTER (WHERE COALESCE(e.epinephrine,0) > 0) > 0)::integer AS epinephrine_any,
           (COUNT(*) FILTER (WHERE COALESCE(e.norepinephrine,0) > 0) > 0)::integer AS norepinephrine_any,
           (COUNT(*) FILTER (WHERE COALESCE(e.phenylephrine,0) > 0) > 0)::integer AS phenylephrine_any,
           (COUNT(*) FILTER (WHERE COALESCE(e.vasopressin,0) > 0) > 0)::integer AS vasopressin_any
    FROM tmp_mimic_e_vaso AS e
    WHERE e.stay_id = c.stay_id AND e.starttime <= c.cutoff
      AND COALESCE(e.endtime,c.cutoff + INTERVAL '1 second') > c.icu_intime
) AS va ON TRUE
LEFT JOIN LATERAL (
    SELECT
        (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'propofol' AND e.endtime > c.icu_intime) > 0)::integer AS propofol_infusion_any,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'propofol' AND e.starttime <= c.gcs_time AND e.endtime > c.gcs_time) > 0)::integer END AS propofol_infusion_at_gcs,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'propofol' AND e.starttime <= c.gcs_time AND e.endtime > GREATEST(c.icu_intime,c.gcs_time - INTERVAL '2 hours')) > 0)::integer END AS propofol_infusion_gcs_prev2h,
        (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'dexmedetomidine' AND e.endtime > c.icu_intime) > 0)::integer AS dexmedetomidine_infusion_any,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'dexmedetomidine' AND e.starttime <= c.gcs_time AND e.endtime > c.gcs_time) > 0)::integer END AS dexmedetomidine_infusion_at_gcs,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'dexmedetomidine' AND e.starttime <= c.gcs_time AND e.endtime > GREATEST(c.icu_intime,c.gcs_time - INTERVAL '2 hours')) > 0)::integer END AS dexmedetomidine_infusion_gcs_prev2h,
        (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'midazolam' AND e.endtime > c.icu_intime) > 0)::integer AS midazolam_infusion_any,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'midazolam' AND e.starttime <= c.gcs_time AND e.endtime > c.gcs_time) > 0)::integer END AS midazolam_infusion_at_gcs,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'midazolam' AND e.starttime <= c.gcs_time AND e.endtime > GREATEST(c.icu_intime,c.gcs_time - INTERVAL '2 hours')) > 0)::integer END AS midazolam_infusion_gcs_prev2h,
        (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'fentanyl' AND e.endtime > c.icu_intime) > 0)::integer AS fentanyl_infusion_any,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'fentanyl' AND e.starttime <= c.gcs_time AND e.endtime > c.gcs_time) > 0)::integer END AS fentanyl_infusion_at_gcs,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug = 'fentanyl' AND e.starttime <= c.gcs_time AND e.endtime > GREATEST(c.icu_intime,c.gcs_time - INTERVAL '2 hours')) > 0)::integer END AS fentanyl_infusion_gcs_prev2h,
        (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug IN ('propofol','dexmedetomidine','midazolam') AND e.endtime > c.icu_intime) > 0)::integer AS sedative_infusion_any,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug IN ('propofol','dexmedetomidine','midazolam') AND e.starttime <= c.gcs_time AND e.endtime > c.gcs_time) > 0)::integer END AS sedative_infusion_at_gcs,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.drug IN ('propofol','dexmedetomidine','midazolam') AND e.starttime <= c.gcs_time AND e.endtime > GREATEST(c.icu_intime,c.gcs_time - INTERVAL '2 hours')) > 0)::integer END AS sedative_infusion_gcs_prev2h,
        (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND TRUE AND e.endtime > c.icu_intime) > 0)::integer AS sedative_or_fentanyl_infusion_any,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND TRUE AND e.starttime <= c.gcs_time AND e.endtime > c.gcs_time) > 0)::integer END AS sedative_or_fentanyl_infusion_at_gcs,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND TRUE AND e.starttime <= c.gcs_time AND e.endtime > GREATEST(c.icu_intime,c.gcs_time - INTERVAL '2 hours')) > 0)::integer END AS sedative_or_fentanyl_infusion_gcs_prev2h,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 0 AND e.positive_admin_record = 1 AND e.drug IN ('propofol','dexmedetomidine','midazolam') AND e.starttime BETWEEN GREATEST(c.icu_intime,c.gcs_time - INTERVAL '2 hours') AND c.gcs_time) > 0)::integer END AS sedative_noninfusion_gcs_prev2h,
        CASE WHEN c.gcs_time IS NULL THEN NULL ELSE (COUNT(*) FILTER (WHERE e.infusion_proxy = 0 AND e.positive_admin_record = 1 AND e.drug = 'fentanyl' AND e.starttime BETWEEN GREATEST(c.icu_intime,c.gcs_time - INTERVAL '2 hours') AND c.gcs_time) > 0)::integer END AS fentanyl_noninfusion_gcs_prev2h,
        COUNT(*)::integer AS med_candidate_n,
        COUNT(*) FILTER (WHERE e.valid_status = 0)::integer AS med_excluded_status_n,
        COUNT(*) FILTER (WHERE e.infusion_proxy = 1 AND e.endtime > c.icu_intime)::integer AS med_infusion_interval_n,
        COUNT(*) FILTER (WHERE e.positive_admin_record = 1 AND e.infusion_proxy = 0 AND e.starttime >= c.icu_intime)::integer AS med_noninfusion_admin_n,
        COUNT(*) FILTER (WHERE e.valid_status = 1 AND (e.endtime IS NULL OR e.endtime <= e.starttime))::integer AS med_bad_duration_n,
        STRING_AGG(DISTINCT e.itemid::text, ' | ' ORDER BY e.itemid::text) FILTER (WHERE e.infusion_proxy = 1 AND e.endtime > c.icu_intime) AS med_infusion_itemids
    FROM tmp_mimic_e_med AS e
    WHERE e.stay_id = c.stay_id AND e.starttime <= c.cutoff
      AND (e.starttime >= c.icu_intime OR e.endtime > c.icu_intime)
) AS m ON TRUE
LEFT JOIN LATERAL (
    SELECT COUNT(*)::integer AS lactate_raw_n,
           COUNT(*) FILTER (WHERE valid_lactate = 1)::integer AS lactate_valid_n,
           (COUNT(*) FILTER (WHERE valid_lactate = 1) > 0)::integer AS lactate_available,
           COUNT(*) FILTER (WHERE valid_unit = 0)::integer AS lactate_unknown_unit_n,
           COUNT(*) FILTER (WHERE valuenum IS NULL OR NOT (valuenum > 0 AND valuenum < 'Infinity'::double precision))::integer AS lactate_invalid_numeric_n,
           COUNT(*) FILTER (WHERE valid_lactate = 1 AND valuenum > 30)::integer AS lactate_gt30_n,
           MAX(valuenum) FILTER (WHERE valid_lactate = 1) AS lactate_max,
           STRING_AGG(DISTINCT COALESCE(valueuom,'[NULL]'), ' | ' ORDER BY COALESCE(valueuom,'[NULL]')) AS lactate_units
    FROM tmp_mimic_e_lactate AS e
    WHERE e.stay_id = c.stay_id AND e.charttime <= c.cutoff
) AS l ON TRUE
LEFT JOIN LATERAL (
    SELECT e.valuenum AS lactate_last, e.charttime AS lactate_last_time
    FROM tmp_mimic_e_lactate AS e
    WHERE e.stay_id = c.stay_id AND e.charttime <= c.cutoff AND e.valid_lactate = 1
    ORDER BY e.charttime DESC, e.labevent_id DESC
    LIMIT 1
) AS ll ON TRUE;
CREATE UNIQUE INDEX tmp_mimic_e_by_cutoff_idx ON tmp_mimic_e_by_cutoff (stay_id,h);
ANALYZE tmp_mimic_e_by_cutoff;

-- ============================================================================
-- STEP 12A (V2). Source dictionaries for the respiratory and pressor audits.
-- The five respiratory item IDs follow the public upstream concepts.
-- The five pressor IDs follow the public individual medication concepts.
-- Global dictionary QC is repeated in every exported row.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_source_map ON COMMIT PRESERVE ROWS AS
SELECT m.itemid, m.source_group, m.signal, d.label AS local_label,
       d.linksto AS local_linksto,
       CASE WHEN d.itemid IS NOT NULL
                 AND LOWER(d.linksto) = m.expected_linksto
                 AND LOWER(d.label) LIKE m.label_pattern
            THEN 1 ELSE 0 END::integer AS dictionary_match
FROM (VALUES
    (226732,'respiratory','oxygen_device','chartevents','%delivery%device%'),
    (229314,'respiratory','hamilton_mode','chartevents','%vent%mode%'),
    (223849,'respiratory','ventilator_mode','chartevents','%vent%mode%'),
    (223848,'respiratory','ventilator_type','chartevents','%vent%type%'),
    (227582,'respiratory','bipap_oxygen_flow','chartevents','%bipap%'),
    (221662,'pressor','dopamine','inputevents','%dopamine%'),
    (221289,'pressor','epinephrine','inputevents','%epinephrine%'),
    (221906,'pressor','norepinephrine','inputevents','%norepinephrine%'),
    (221749,'pressor','phenylephrine','inputevents','%phenylephrine%'),
    (222315,'pressor','vasopressin','inputevents','%vasopressin%')
) AS m(itemid, source_group, signal, expected_linksto, label_pattern)
LEFT JOIN mimiciv_icu.d_items AS d ON d.itemid = m.itemid;
CREATE UNIQUE INDEX tmp_mimic_e_source_map_idx ON tmp_mimic_e_source_map (itemid);

-- ============================================================================
-- STEP 12B (V2). NIV evidence by distinct charttime, restricted to final stays.
-- Direct raw records and upstream derived concepts are audited separately.
-- Normalize direct source labels, but keep upstream priority checks aligned
-- with the exact published concept comparisons. Candidate signals do not
-- automatically establish NIV (e.g. BiPAP O2 flow, mode/type label alone).
-- Each source_time row represents a stay/time, NOT an individual event.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_niv_source ON COMMIT PRESERVE ROWS AS
WITH raw_event AS (
    SELECT c.stay_id, ce.charttime, ce.itemid, ce.value, ce.valuenum,
           LOWER(BTRIM(COALESCE(ce.value,''))) AS val
    FROM tmp_gcs24_cohort AS c
    JOIN mimiciv_icu.chartevents AS ce
      ON ce.stay_id = c.stay_id AND ce.subject_id = c.subject_id
     AND ce.hadm_id = c.hadm_id
     AND ce.charttime BETWEEN c.icu_intime AND c.landmark_time_24h
     AND ce.itemid IN (226732,229314,223849,223848,227582)
), raw_class AS (
    SELECT *,
        (itemid = 226732 AND val IN ('bipap mask','cpap mask'))::integer AS core_device,
        (itemid = 229314 AND val IN ('duopap','niv','niv-st'))::integer AS core_mode,
        (itemid IN (223849,223848,229314,226732)
         AND val IN ('bipap','cpap','bilevel','bi-level','nippv','niv','niv-st',
                     'duopap','noninvasive ventilation','non-invasive ventilation',
                     'non invasive ventilation','noninvasive','non-invasive',
                     'bipap mask','cpap mask')
         AND NOT (itemid = 226732 AND val IN ('bipap mask','cpap mask'))
         AND NOT (itemid = 229314 AND val IN ('duopap','niv','niv-st')))::integer AS extra_label,
        CASE WHEN itemid = 227582 AND valuenum > 0
                   AND valuenum < 'Infinity'::double precision THEN 1 ELSE 0 END AS bipap_flow,
        (itemid = 226732 AND val = 'endotracheal tube')::integer AS raw_ett,
        (itemid = 226732 AND val IN ('tracheostomy tube','trach mask'))::integer AS raw_trach
    FROM raw_event
), raw_time AS (
    SELECT stay_id, charttime, 1 AS raw_present,
           MAX(core_device) AS raw_device, MAX(core_mode) AS raw_mode,
           MAX(extra_label) AS raw_extra_label, MAX(bipap_flow) AS raw_bipap_flow,
           MAX(raw_ett) AS raw_ett, MAX(raw_trach) AS raw_trach,
           STRING_AGG(DISTINCT itemid::text || ':' || COALESCE(value,'[NULL]'),
                      ' | ' ORDER BY itemid::text || ':' || COALESCE(value,'[NULL]'))
               FILTER (WHERE core_device = 1 OR core_mode = 1 OR extra_label = 1)
               AS raw_niv_labels
    FROM raw_class
    WHERE NULLIF(val,'') IS NOT NULL OR valuenum IS NOT NULL
    GROUP BY stay_id, charttime
), od_time AS (
    SELECT c.stay_id, o.charttime,
           MAX(CASE WHEN o.o2_delivery_device_1 IN ('Bipap mask ','CPAP mask ')
                      OR o.o2_delivery_device_2 IN ('Bipap mask ','CPAP mask ')
                      OR o.o2_delivery_device_3 IN ('Bipap mask ','CPAP mask ')
                      OR o.o2_delivery_device_4 IN ('Bipap mask ','CPAP mask ')
                    THEN 1 ELSE 0 END) AS upstream_device,
           MAX(CASE WHEN o.o2_delivery_device_1 IN ('Tracheostomy tube','Trach mask ','Endotracheal tube')
                    THEN 1 ELSE 0 END) AS upstream_device_priority,
           1 AS od_present
    FROM tmp_gcs24_cohort AS c
    JOIN mimiciv_derived.oxygen_delivery AS o ON o.stay_id = c.stay_id
     AND o.charttime BETWEEN c.icu_intime AND c.landmark_time_24h
    GROUP BY c.stay_id, o.charttime
), vs_time AS (
    SELECT c.stay_id, v.charttime,
           MAX(CASE WHEN v.ventilator_mode_hamilton IN ('DuoPaP','NIV','NIV-ST')
                    THEN 1 ELSE 0 END) AS upstream_mode,
           MAX(CASE WHEN v.ventilator_mode IN (
               '(S) CMV','APRV','APRV/Biphasic+ApnPress','APRV/Biphasic+ApnVol',
               'APV (cmv)','Ambient','Apnea Ventilation','CMV','CMV/ASSIST',
               'CMV/ASSIST/AutoFlow','CMV/AutoFlow','CPAP/PPS','CPAP/PSV',
               'CPAP/PSV+Apn TCPL','CPAP/PSV+ApnPres','CPAP/PSV+ApnVol',
               'MMV','MMV/AutoFlow','MMV/PSV','MMV/PSV/AutoFlow','P-CMV',
               'PCV+','PCV+/PSV','PCV+Assist','PRES/AC','PRVC/AC','PRVC/SIMV',
               'PSV/SBT','SIMV','SIMV/AutoFlow','SIMV/PRES','SIMV/PSV',
               'SIMV/PSV/AutoFlow','SIMV/VOL','SYNCHRON MASTER','SYNCHRON SLAVE','VOL/AC'
             ) OR v.ventilator_mode_hamilton IN (
               'APRV','APV (cmv)','Ambient','(S) CMV','P-CMV','SIMV',
               'APV (simv)','P-SIMV','VS','ASV'
             ) THEN 1 ELSE 0 END) AS upstream_mode_priority,
           1 AS vs_present
    FROM tmp_gcs24_cohort AS c
    JOIN mimiciv_derived.ventilator_setting AS v ON v.stay_id = c.stay_id
     AND v.charttime BETWEEN c.icu_intime AND c.landmark_time_24h
    GROUP BY c.stay_id, v.charttime
), source_times AS (
    SELECT stay_id, charttime FROM raw_time
    UNION SELECT stay_id, charttime FROM od_time
    UNION SELECT stay_id, charttime FROM vs_time
), combined AS (
    SELECT t.stay_id, t.charttime,
           COALESCE(r.raw_present,0) AS raw_present,
           COALESCE(r.raw_device,0) AS raw_device,
           COALESCE(r.raw_mode,0) AS raw_mode,
           GREATEST(COALESCE(r.raw_device,0),COALESCE(r.raw_mode,0)) AS raw_core,
           COALESCE(r.raw_extra_label,0) AS raw_extra_label,
           COALESCE(r.raw_bipap_flow,0) AS raw_bipap_flow,
           COALESCE(r.raw_ett,0) AS raw_ett, COALESCE(r.raw_trach,0) AS raw_trach,
           r.raw_niv_labels,
           GREATEST(COALESCE(o.od_present,0),COALESCE(v.vs_present,0)) AS upstream_present,
           GREATEST(COALESCE(o.upstream_device,0),COALESCE(v.upstream_mode,0)) AS upstream_core,
           GREATEST(COALESCE(o.upstream_device_priority,0),COALESCE(v.upstream_mode_priority,0)) AS upstream_priority
    FROM source_times AS t
    LEFT JOIN raw_time AS r USING (stay_id,charttime)
    LEFT JOIN od_time AS o USING (stay_id,charttime)
    LEFT JOIN vs_time AS v USING (stay_id,charttime)
)
SELECT b.*,
       CASE WHEN EXISTS (
           SELECT 1 FROM tmp_mimic_e_vent AS e
           WHERE e.stay_id = b.stay_id AND e.ventilation_status = 'NonInvasiveVent'
             AND e.starttime <= b.charttime
             AND (e.endtime IS NULL OR e.endtime >= b.charttime)
       ) THEN 1 ELSE 0 END AS in_derived_niv_closed,
       CASE WHEN EXISTS (
           SELECT 1 FROM tmp_mimic_e_vent AS e
           WHERE e.stay_id = b.stay_id AND e.ventilation_status IN ('InvasiveVent','Tracheostomy')
             AND e.starttime <= b.charttime
             AND (e.endtime IS NULL OR e.endtime > b.charttime)
       ) THEN 1 ELSE 0 END AS in_derived_imv_or_trach
FROM combined AS b;
CREATE UNIQUE INDEX tmp_mimic_e_niv_source_idx ON tmp_mimic_e_niv_source (stay_id,charttime);
ANALYZE tmp_mimic_e_niv_source;

-- ============================================================================
-- STEP 12C (V2). Raw INPUTEVENTS pressor audit, using the same five medication
-- concepts as the original definition. Retain original positive-rate records
-- for source QC, plus a narrower infusion proxy with valid status and duration.
-- Do not treat the narrower proxy as a gold standard or replace derived rates.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_raw_vaso ON COMMIT PRESERVE ROWS AS
WITH candidate AS (
    SELECT c.stay_id, ie.itemid, m.signal AS drug, ie.starttime, ie.endtime,
           ie.rate, ie.amount, ie.rateuom, ie.ordercategorydescription,
           CASE WHEN LOWER(BTRIM(COALESCE(ie.statusdescription,''))) IN
                     ('rewritten','flushed','cancelled','canceled')
                THEN 0 ELSE 1 END AS valid_status
    FROM tmp_gcs24_cohort AS c
    JOIN mimiciv_icu.inputevents AS ie
      ON ie.stay_id = c.stay_id AND ie.subject_id = c.subject_id
     AND ie.hadm_id = c.hadm_id
     AND ie.starttime <= c.landmark_time_24h
     AND COALESCE(ie.endtime,c.landmark_time_24h + INTERVAL '1 second') > c.icu_intime
    JOIN tmp_mimic_e_source_map AS m ON m.itemid = ie.itemid AND m.source_group = 'pressor'
)
SELECT *,
       CASE WHEN rate > 0 AND rate < 'Infinity'::double precision
            THEN 1 ELSE 0 END AS positive_rate,
       CASE WHEN rate > 0 AND rate < 'Infinity'::double precision AND valid_status = 1
                 AND endtime > starttime + INTERVAL '1 minute'
                 AND LOWER(COALESCE(ordercategorydescription,'')) NOT LIKE '%bolus%'
                 AND LOWER(COALESCE(ordercategorydescription,'')) NOT LIKE '%push%'
            THEN 1 ELSE 0 END AS infusion_proxy
FROM candidate;
CREATE INDEX tmp_mimic_e_raw_vaso_idx ON tmp_mimic_e_raw_vaso (stay_id,starttime,endtime);
ANALYZE tmp_mimic_e_raw_vaso;

-- ============================================================================
-- STEP 12D (V2). Window-specific source audit. Every eligible stay has 3 rows.
-- All *_time_n count distinct charttimes, not minutes or treatment duration.
-- 'Raw only' is discordance of documentation vs derived interval, not proof
-- of missed clinical NIV. A competing airway/mode, isolated record, interval
-- boundary, or local concept version can explain discordance.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_source_qc ON COMMIT PRESERVE ROWS AS
SELECT w.stay_id, w.h, r.*, p.*,
       CASE WHEN r.raw_niv_core_any = 1 AND w.niv_any = 1 THEN 'both'
            WHEN r.raw_niv_core_any = 1 THEN 'raw_only'
            WHEN w.niv_any = 1 THEN 'derived_only' ELSE 'neither' END AS niv_raw_derived_pattern,
       CASE WHEN r.upstream_niv_core_any = 1 AND w.niv_any = 1 THEN 'both'
            WHEN r.upstream_niv_core_any = 1 THEN 'upstream_only'
            WHEN w.niv_any = 1 THEN 'derived_only' ELSE 'neither' END AS niv_upstream_derived_pattern,
       CASE WHEN p.raw_vaso_positive_rate_any = 1 AND w.vasopressor_any = 1 THEN 'both'
            WHEN p.raw_vaso_positive_rate_any = 1 THEN 'raw_only'
            WHEN w.vasopressor_any = 1 THEN 'derived_only' ELSE 'neither' END AS vaso_raw_derived_pattern,
       (w.imv_any = 1 AND w.niv_any = 0)::integer AS imv_without_recorded_niv
FROM tmp_mimic_e_by_cutoff AS w
JOIN tmp_gcs24_cohort AS c ON c.stay_id = w.stay_id
LEFT JOIN LATERAL (
    SELECT
        COUNT(*) FILTER (WHERE a.raw_present = 1)::integer AS raw_resp_chart_time_n,
        COUNT(*) FILTER (WHERE a.upstream_present = 1)::integer AS upstream_resp_time_n,
        (COUNT(*) FILTER (WHERE a.raw_device = 1) > 0)::integer AS raw_niv_device_any,
        (COUNT(*) FILTER (WHERE a.raw_mode = 1) > 0)::integer AS raw_niv_hamilton_mode_any,
        (COUNT(*) FILTER (WHERE a.raw_core = 1) > 0)::integer AS raw_niv_core_any,
        COUNT(*) FILTER (WHERE a.raw_core = 1)::integer AS raw_niv_core_time_n,
        MIN(a.charttime) FILTER (WHERE a.raw_core = 1) AS raw_niv_core_first_time,
        MAX(a.charttime) FILTER (WHERE a.raw_core = 1) AS raw_niv_core_last_time,
        (COUNT(*) FILTER (WHERE a.raw_extra_label = 1) > 0)::integer AS raw_niv_extra_label_any,
        (COUNT(*) FILTER (WHERE a.raw_bipap_flow = 1) > 0)::integer AS raw_bipap_flow_any,
        (COUNT(*) FILTER (WHERE a.raw_ett = 1) > 0)::integer AS raw_ett_device_any,
        (COUNT(*) FILTER (WHERE a.raw_trach = 1) > 0)::integer AS raw_trach_device_any,
        STRING_AGG(DISTINCT a.raw_niv_labels, ' || ' ORDER BY a.raw_niv_labels) AS raw_niv_labels,
        (COUNT(*) FILTER (WHERE a.upstream_core = 1) > 0)::integer AS upstream_niv_core_any,
        COUNT(*) FILTER (WHERE a.upstream_core = 1)::integer AS upstream_niv_core_time_n,
        COUNT(*) FILTER (WHERE a.upstream_core = 1 AND a.upstream_priority = 1)::integer AS upstream_niv_priority_conflict_time_n,
        COUNT(*) FILTER (WHERE a.upstream_core = 1 AND a.upstream_priority = 0)::integer AS upstream_niv_unopposed_time_n,
        COUNT(*) FILTER (WHERE a.raw_core = 1 AND a.upstream_core = 0)::integer AS raw_niv_no_upstream_core_time_n,
        COUNT(*) FILTER (WHERE a.raw_core = 1 AND a.in_derived_niv_closed = 0)::integer AS raw_niv_outside_interval_time_n,
        COUNT(*) FILTER (WHERE a.raw_core = 1 AND a.in_derived_imv_or_trach = 1)::integer AS raw_niv_during_derived_imv_trach_time_n,
        COUNT(*) FILTER (WHERE a.upstream_core = 1 AND a.upstream_priority = 0
                            AND a.in_derived_niv_closed = 0)::integer AS upstream_niv_unopposed_outside_interval_time_n
    FROM tmp_mimic_e_niv_source AS a
    WHERE a.stay_id = w.stay_id AND a.charttime <= w.cutoff
) AS r ON TRUE
LEFT JOIN LATERAL (
    SELECT
        COUNT(*)::integer AS raw_vaso_candidate_n,
        COUNT(*) FILTER (WHERE e.positive_rate = 1)::integer AS raw_vaso_positive_rate_n,
        (COUNT(*) FILTER (WHERE e.positive_rate = 1) > 0)::integer AS raw_vaso_positive_rate_any,
        (COUNT(*) FILTER (WHERE e.infusion_proxy = 1) > 0)::integer AS raw_vaso_infusion_any,
        COUNT(*) FILTER (WHERE e.positive_rate = 1 AND e.valid_status = 0)::integer AS raw_vaso_excluded_status_positive_n,
        COUNT(*) FILTER (WHERE e.positive_rate = 1 AND (e.endtime IS NULL OR e.endtime <= e.starttime))::integer AS raw_vaso_bad_duration_positive_n,
        (COUNT(*) FILTER (WHERE e.positive_rate = 1 AND e.drug = 'dopamine') > 0)::integer AS raw_dopamine_any,
        (COUNT(*) FILTER (WHERE e.positive_rate = 1 AND e.drug = 'epinephrine') > 0)::integer AS raw_epinephrine_any,
        (COUNT(*) FILTER (WHERE e.positive_rate = 1 AND e.drug = 'norepinephrine') > 0)::integer AS raw_norepinephrine_any,
        (COUNT(*) FILTER (WHERE e.positive_rate = 1 AND e.drug = 'phenylephrine') > 0)::integer AS raw_phenylephrine_any,
        (COUNT(*) FILTER (WHERE e.positive_rate = 1 AND e.drug = 'vasopressin') > 0)::integer AS raw_vasopressin_any
    FROM tmp_mimic_e_raw_vaso AS e
    WHERE e.stay_id = w.stay_id AND e.starttime <= w.cutoff
      AND COALESCE(e.endtime,w.cutoff + INTERVAL '1 second') > c.icu_intime
) AS p ON TRUE;
CREATE UNIQUE INDEX tmp_mimic_e_source_qc_idx ON tmp_mimic_e_source_qc (stay_id,h);
ANALYZE tmp_mimic_e_source_qc;

-- ============================================================================
-- STEP 13. Paired export: one row per original landmark stay.
-- The 0-6h NIV and pressor fields and cutoff IMV flags are original-definition
-- checks. Compare against original dataset (expected 36, 439, 503, 382).
-- All other fields are additional descriptive/QC variables.
-- Global dictionary QC is repeated in each row; do not sum it across rows.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_final ON COMMIT PRESERVE ROWS AS
WITH dictionary_qc AS (
    SELECT COUNT(*)::integer AS med_dictionary_expected_n,
           SUM(dictionary_match)::integer AS med_dictionary_match_n,
           STRING_AGG(itemid::text || ':' || COALESCE(local_label,'[NOT FOUND]')
                      || ' [' || COALESCE(local_linksto,'NULL') || ']',
                      ' | ' ORDER BY itemid) AS med_dictionary_labels_qc
    FROM tmp_mimic_e_med_map
), source_dictionary_qc AS (
    SELECT COUNT(*) FILTER (WHERE source_group = 'respiratory')::integer AS resp_dictionary_expected_n,
           SUM(dictionary_match) FILTER (WHERE source_group = 'respiratory')::integer AS resp_dictionary_match_n,
           COUNT(*) FILTER (WHERE source_group = 'pressor')::integer AS raw_vaso_dictionary_expected_n,
           SUM(dictionary_match) FILTER (WHERE source_group = 'pressor')::integer AS raw_vaso_dictionary_match_n,
           STRING_AGG(itemid::text || ':' || COALESCE(local_label,'[NOT FOUND]')
                      || ' [' || COALESCE(local_linksto,'NULL') || ']',
                      ' | ' ORDER BY itemid) AS source_dictionary_labels_qc
    FROM tmp_mimic_e_source_map
)
SELECT c.subject_id, c.hadm_id, c.stay_id, c.icu_intime,
       g.gcs_last_12h, g.gcs_last_24h,
       g.gcs_last_time_12h, g.gcs_last_time_24h,
       w6.niv_any AS niv_any_0_6h,
       w6.vasopressor_any AS vasopressor_any_0_6h,
       w12.imv_status AS imv_status_12h,
       w24.imv_status AS imv_status_24h,
       d.med_dictionary_expected_n, d.med_dictionary_match_n, d.med_dictionary_labels_qc,
       w6.niv_interval_n AS niv_interval_n_0_6h,
       w6.niv_first_time AS niv_first_time_0_6h,
       w6.niv_last_time AS niv_last_time_0_6h,
       w6.vasopressor_interval_n AS vasopressor_interval_n_0_6h,
       w6.vasopressor_first_time AS vasopressor_first_time_0_6h,
       w6.vasopressor_last_time AS vasopressor_last_time_0_6h,
       w6.dopamine_any AS dopamine_any_0_6h,
       w6.epinephrine_any AS epinephrine_any_0_6h,
       w6.norepinephrine_any AS norepinephrine_any_0_6h,
       w6.phenylephrine_any AS phenylephrine_any_0_6h,
       w6.vasopressin_any AS vasopressin_any_0_6h,
       w12.niv_any AS niv_any_0_12h,
       w12.niv_interval_n AS niv_interval_n_0_12h,
       w12.niv_first_time AS niv_first_time_0_12h,
       w12.niv_last_time AS niv_last_time_0_12h,
       w12.imv_any AS imv_any_0_12h,
       w12.imv_interval_n AS imv_interval_n_0_12h,
       w12.imv_first_time AS imv_first_time_0_12h,
       w12.imv_last_time AS imv_last_time_0_12h,
       w12.niv_status AS niv_status_12h,
       w12.vent_status_list AS vent_status_list_12h,
       (w12.niv_status = 1 AND w12.imv_status = 1)::integer AS simultaneous_niv_imv_12h,
       w12.vent_interval_n AS vent_interval_n_0_12h,
       w12.vent_null_end_n AS vent_null_end_n_0_12h,
       w12.vent_nonpositive_duration_n AS vent_nonpositive_duration_n_0_12h,
       w12.niv_to_imv_documented AS niv_to_imv_documented_0_12h,
       w12.niv_to_imv_first_imv_start AS niv_to_imv_first_imv_start_0_12h,
       w12.vasopressor_any AS vasopressor_any_0_12h,
       w12.vasopressor_interval_n AS vasopressor_interval_n_0_12h,
       w12.vasopressor_first_time AS vasopressor_first_time_0_12h,
       w12.vasopressor_last_time AS vasopressor_last_time_0_12h,
       w12.vasopressor_null_end_n AS vasopressor_null_end_n_0_12h,
       w12.vasopressor_nonpositive_duration_n AS vasopressor_nonpositive_duration_n_0_12h,
       w12.dopamine_any AS dopamine_any_0_12h,
       w12.epinephrine_any AS epinephrine_any_0_12h,
       w12.norepinephrine_any AS norepinephrine_any_0_12h,
       w12.phenylephrine_any AS phenylephrine_any_0_12h,
       w12.vasopressin_any AS vasopressin_any_0_12h,
       w12.vasopressor_status AS vasopressor_status_12h,
       w12.propofol_infusion_any AS propofol_infusion_any_0_12h,
       w12.propofol_infusion_at_gcs AS propofol_infusion_at_gcs_12h,
       w12.propofol_infusion_gcs_prev2h AS propofol_infusion_gcs_prev2h_12h,
       w12.dexmedetomidine_infusion_any AS dexmedetomidine_infusion_any_0_12h,
       w12.dexmedetomidine_infusion_at_gcs AS dexmedetomidine_infusion_at_gcs_12h,
       w12.dexmedetomidine_infusion_gcs_prev2h AS dexmedetomidine_infusion_gcs_prev2h_12h,
       w12.midazolam_infusion_any AS midazolam_infusion_any_0_12h,
       w12.midazolam_infusion_at_gcs AS midazolam_infusion_at_gcs_12h,
       w12.midazolam_infusion_gcs_prev2h AS midazolam_infusion_gcs_prev2h_12h,
       w12.fentanyl_infusion_any AS fentanyl_infusion_any_0_12h,
       w12.fentanyl_infusion_at_gcs AS fentanyl_infusion_at_gcs_12h,
       w12.fentanyl_infusion_gcs_prev2h AS fentanyl_infusion_gcs_prev2h_12h,
       w12.sedative_infusion_any AS sedative_infusion_any_0_12h,
       w12.sedative_infusion_at_gcs AS sedative_infusion_at_gcs_12h,
       w12.sedative_infusion_gcs_prev2h AS sedative_infusion_gcs_prev2h_12h,
       w12.sedative_or_fentanyl_infusion_any AS sedative_or_fentanyl_infusion_any_0_12h,
       w12.sedative_or_fentanyl_infusion_at_gcs AS sedative_or_fentanyl_infusion_at_gcs_12h,
       w12.sedative_or_fentanyl_infusion_gcs_prev2h AS sedative_or_fentanyl_infusion_gcs_prev2h_12h,
       w12.sedative_noninfusion_gcs_prev2h AS sedative_noninfusion_gcs_prev2h_12h,
       w12.fentanyl_noninfusion_gcs_prev2h AS fentanyl_noninfusion_gcs_prev2h_12h,
       w12.med_candidate_n AS med_candidate_n_0_12h,
       w12.med_excluded_status_n AS med_excluded_status_n_0_12h,
       w12.med_infusion_interval_n AS med_infusion_interval_n_0_12h,
       w12.med_noninfusion_admin_n AS med_noninfusion_admin_n_0_12h,
       w12.med_bad_duration_n AS med_bad_duration_n_0_12h,
       w12.med_infusion_itemids AS med_infusion_itemids_0_12h,
       w12.lactate_raw_n AS lactate_raw_n_m6_12h,
       w12.lactate_valid_n AS lactate_valid_n_m6_12h,
       w12.lactate_available AS lactate_available_m6_12h,
       w12.lactate_unknown_unit_n AS lactate_unknown_unit_n_m6_12h,
       w12.lactate_invalid_numeric_n AS lactate_invalid_numeric_n_m6_12h,
       w12.lactate_gt30_n AS lactate_gt30_n_m6_12h,
       w12.lactate_max AS lactate_max_m6_12h,
       w12.lactate_units AS lactate_units_m6_12h,
       w12.lactate_last AS lactate_last_m6_12h,
       w12.lactate_last_time AS lactate_last_time_m6_12h,
       w24.niv_any AS niv_any_0_24h,
       w24.niv_interval_n AS niv_interval_n_0_24h,
       w24.niv_first_time AS niv_first_time_0_24h,
       w24.niv_last_time AS niv_last_time_0_24h,
       w24.imv_any AS imv_any_0_24h,
       w24.imv_interval_n AS imv_interval_n_0_24h,
       w24.imv_first_time AS imv_first_time_0_24h,
       w24.imv_last_time AS imv_last_time_0_24h,
       w24.niv_status AS niv_status_24h,
       w24.vent_status_list AS vent_status_list_24h,
       (w24.niv_status = 1 AND w24.imv_status = 1)::integer AS simultaneous_niv_imv_24h,
       w24.vent_interval_n AS vent_interval_n_0_24h,
       w24.vent_null_end_n AS vent_null_end_n_0_24h,
       w24.vent_nonpositive_duration_n AS vent_nonpositive_duration_n_0_24h,
       w24.niv_to_imv_documented AS niv_to_imv_documented_0_24h,
       w24.niv_to_imv_first_imv_start AS niv_to_imv_first_imv_start_0_24h,
       w24.vasopressor_any AS vasopressor_any_0_24h,
       w24.vasopressor_interval_n AS vasopressor_interval_n_0_24h,
       w24.vasopressor_first_time AS vasopressor_first_time_0_24h,
       w24.vasopressor_last_time AS vasopressor_last_time_0_24h,
       w24.vasopressor_null_end_n AS vasopressor_null_end_n_0_24h,
       w24.vasopressor_nonpositive_duration_n AS vasopressor_nonpositive_duration_n_0_24h,
       w24.dopamine_any AS dopamine_any_0_24h,
       w24.epinephrine_any AS epinephrine_any_0_24h,
       w24.norepinephrine_any AS norepinephrine_any_0_24h,
       w24.phenylephrine_any AS phenylephrine_any_0_24h,
       w24.vasopressin_any AS vasopressin_any_0_24h,
       w24.vasopressor_status AS vasopressor_status_24h,
       w24.propofol_infusion_any AS propofol_infusion_any_0_24h,
       w24.propofol_infusion_at_gcs AS propofol_infusion_at_gcs_24h,
       w24.propofol_infusion_gcs_prev2h AS propofol_infusion_gcs_prev2h_24h,
       w24.dexmedetomidine_infusion_any AS dexmedetomidine_infusion_any_0_24h,
       w24.dexmedetomidine_infusion_at_gcs AS dexmedetomidine_infusion_at_gcs_24h,
       w24.dexmedetomidine_infusion_gcs_prev2h AS dexmedetomidine_infusion_gcs_prev2h_24h,
       w24.midazolam_infusion_any AS midazolam_infusion_any_0_24h,
       w24.midazolam_infusion_at_gcs AS midazolam_infusion_at_gcs_24h,
       w24.midazolam_infusion_gcs_prev2h AS midazolam_infusion_gcs_prev2h_24h,
       w24.fentanyl_infusion_any AS fentanyl_infusion_any_0_24h,
       w24.fentanyl_infusion_at_gcs AS fentanyl_infusion_at_gcs_24h,
       w24.fentanyl_infusion_gcs_prev2h AS fentanyl_infusion_gcs_prev2h_24h,
       w24.sedative_infusion_any AS sedative_infusion_any_0_24h,
       w24.sedative_infusion_at_gcs AS sedative_infusion_at_gcs_24h,
       w24.sedative_infusion_gcs_prev2h AS sedative_infusion_gcs_prev2h_24h,
       w24.sedative_or_fentanyl_infusion_any AS sedative_or_fentanyl_infusion_any_0_24h,
       w24.sedative_or_fentanyl_infusion_at_gcs AS sedative_or_fentanyl_infusion_at_gcs_24h,
       w24.sedative_or_fentanyl_infusion_gcs_prev2h AS sedative_or_fentanyl_infusion_gcs_prev2h_24h,
       w24.sedative_noninfusion_gcs_prev2h AS sedative_noninfusion_gcs_prev2h_24h,
       w24.fentanyl_noninfusion_gcs_prev2h AS fentanyl_noninfusion_gcs_prev2h_24h,
       w24.med_candidate_n AS med_candidate_n_0_24h,
       w24.med_excluded_status_n AS med_excluded_status_n_0_24h,
       w24.med_infusion_interval_n AS med_infusion_interval_n_0_24h,
       w24.med_noninfusion_admin_n AS med_noninfusion_admin_n_0_24h,
       w24.med_bad_duration_n AS med_bad_duration_n_0_24h,
       w24.med_infusion_itemids AS med_infusion_itemids_0_24h,
       w24.lactate_raw_n AS lactate_raw_n_m6_24h,
       w24.lactate_valid_n AS lactate_valid_n_m6_24h,
       w24.lactate_available AS lactate_available_m6_24h,
       w24.lactate_unknown_unit_n AS lactate_unknown_unit_n_m6_24h,
       w24.lactate_invalid_numeric_n AS lactate_invalid_numeric_n_m6_24h,
       w24.lactate_gt30_n AS lactate_gt30_n_m6_24h,
       w24.lactate_max AS lactate_max_m6_24h,
       w24.lactate_units AS lactate_units_m6_24h,
       w24.lactate_last AS lactate_last_m6_24h,
       w24.lactate_last_time AS lactate_last_time_m6_24h,
       CASE WHEN w12.imv_status = 0 AND w24.imv_status = 1 THEN '0_to_1'
            WHEN w12.imv_status = 1 AND w24.imv_status = 0 THEN '1_to_0'
            WHEN w12.imv_status = 1 AND w24.imv_status = 1 THEN '1_to_1'
            ELSE '0_to_0' END AS imv_cutoff_pattern,
       COUNT(*) OVER ()::integer AS cohort_n_qc,
       -- V2 source audit fields; appended without changing the v1 export.
       sd.resp_dictionary_expected_n,
       sd.resp_dictionary_match_n,
       sd.raw_vaso_dictionary_expected_n,
       sd.raw_vaso_dictionary_match_n,
       sd.source_dictionary_labels_qc,
       w6.imv_any AS imv_any_0_6h,
       w6.imv_interval_n AS imv_interval_n_0_6h,
       w6.imv_first_time AS imv_first_time_0_6h,
       w6.imv_last_time AS imv_last_time_0_6h,
       w6.imv_status AS imv_status_6h,
       w6.niv_status AS niv_status_6h,
       w6.vasopressor_status AS vasopressor_status_6h,
       q6.raw_resp_chart_time_n AS raw_resp_chart_time_n_0_6h,
       q6.upstream_resp_time_n AS upstream_resp_time_n_0_6h,
       q6.raw_niv_device_any AS raw_niv_device_any_0_6h,
       q6.raw_niv_hamilton_mode_any AS raw_niv_hamilton_mode_any_0_6h,
       q6.raw_niv_core_any AS raw_niv_core_any_0_6h,
       q6.raw_niv_core_time_n AS raw_niv_core_time_n_0_6h,
       q6.raw_niv_core_first_time AS raw_niv_core_first_time_0_6h,
       q6.raw_niv_core_last_time AS raw_niv_core_last_time_0_6h,
       q6.raw_niv_extra_label_any AS raw_niv_extra_label_any_0_6h,
       q6.raw_bipap_flow_any AS raw_bipap_flow_any_0_6h,
       q6.raw_ett_device_any AS raw_ett_device_any_0_6h,
       q6.raw_trach_device_any AS raw_trach_device_any_0_6h,
       q6.raw_niv_labels AS raw_niv_labels_0_6h,
       q6.upstream_niv_core_any AS upstream_niv_core_any_0_6h,
       q6.upstream_niv_core_time_n AS upstream_niv_core_time_n_0_6h,
       q6.upstream_niv_priority_conflict_time_n AS upstream_niv_priority_conflict_time_n_0_6h,
       q6.upstream_niv_unopposed_time_n AS upstream_niv_unopposed_time_n_0_6h,
       q6.raw_niv_no_upstream_core_time_n AS raw_niv_no_upstream_core_time_n_0_6h,
       q6.raw_niv_outside_interval_time_n AS raw_niv_outside_interval_time_n_0_6h,
       q6.raw_niv_during_derived_imv_trach_time_n AS raw_niv_during_derived_imv_trach_time_n_0_6h,
       q6.upstream_niv_unopposed_outside_interval_time_n AS upstream_niv_unopposed_outside_interval_time_n_0_6h,
       q6.raw_vaso_candidate_n AS raw_vaso_candidate_n_0_6h,
       q6.raw_vaso_positive_rate_n AS raw_vaso_positive_rate_n_0_6h,
       q6.raw_vaso_positive_rate_any AS raw_vaso_positive_rate_any_0_6h,
       q6.raw_vaso_infusion_any AS raw_vaso_infusion_any_0_6h,
       q6.raw_vaso_excluded_status_positive_n AS raw_vaso_excluded_status_positive_n_0_6h,
       q6.raw_vaso_bad_duration_positive_n AS raw_vaso_bad_duration_positive_n_0_6h,
       q6.raw_dopamine_any AS raw_dopamine_any_0_6h,
       q6.raw_epinephrine_any AS raw_epinephrine_any_0_6h,
       q6.raw_norepinephrine_any AS raw_norepinephrine_any_0_6h,
       q6.raw_phenylephrine_any AS raw_phenylephrine_any_0_6h,
       q6.raw_vasopressin_any AS raw_vasopressin_any_0_6h,
       q6.niv_raw_derived_pattern AS niv_raw_derived_pattern_0_6h,
       q6.niv_upstream_derived_pattern AS niv_upstream_derived_pattern_0_6h,
       q6.vaso_raw_derived_pattern AS vaso_raw_derived_pattern_0_6h,
       q6.imv_without_recorded_niv AS imv_without_recorded_niv_0_6h,
       q12.raw_resp_chart_time_n AS raw_resp_chart_time_n_0_12h,
       q12.upstream_resp_time_n AS upstream_resp_time_n_0_12h,
       q12.raw_niv_device_any AS raw_niv_device_any_0_12h,
       q12.raw_niv_hamilton_mode_any AS raw_niv_hamilton_mode_any_0_12h,
       q12.raw_niv_core_any AS raw_niv_core_any_0_12h,
       q12.raw_niv_core_time_n AS raw_niv_core_time_n_0_12h,
       q12.raw_niv_core_first_time AS raw_niv_core_first_time_0_12h,
       q12.raw_niv_core_last_time AS raw_niv_core_last_time_0_12h,
       q12.raw_niv_extra_label_any AS raw_niv_extra_label_any_0_12h,
       q12.raw_bipap_flow_any AS raw_bipap_flow_any_0_12h,
       q12.raw_ett_device_any AS raw_ett_device_any_0_12h,
       q12.raw_trach_device_any AS raw_trach_device_any_0_12h,
       q12.raw_niv_labels AS raw_niv_labels_0_12h,
       q12.upstream_niv_core_any AS upstream_niv_core_any_0_12h,
       q12.upstream_niv_core_time_n AS upstream_niv_core_time_n_0_12h,
       q12.upstream_niv_priority_conflict_time_n AS upstream_niv_priority_conflict_time_n_0_12h,
       q12.upstream_niv_unopposed_time_n AS upstream_niv_unopposed_time_n_0_12h,
       q12.raw_niv_no_upstream_core_time_n AS raw_niv_no_upstream_core_time_n_0_12h,
       q12.raw_niv_outside_interval_time_n AS raw_niv_outside_interval_time_n_0_12h,
       q12.raw_niv_during_derived_imv_trach_time_n AS raw_niv_during_derived_imv_trach_time_n_0_12h,
       q12.upstream_niv_unopposed_outside_interval_time_n AS upstream_niv_unopposed_outside_interval_time_n_0_12h,
       q12.raw_vaso_candidate_n AS raw_vaso_candidate_n_0_12h,
       q12.raw_vaso_positive_rate_n AS raw_vaso_positive_rate_n_0_12h,
       q12.raw_vaso_positive_rate_any AS raw_vaso_positive_rate_any_0_12h,
       q12.raw_vaso_infusion_any AS raw_vaso_infusion_any_0_12h,
       q12.raw_vaso_excluded_status_positive_n AS raw_vaso_excluded_status_positive_n_0_12h,
       q12.raw_vaso_bad_duration_positive_n AS raw_vaso_bad_duration_positive_n_0_12h,
       q12.raw_dopamine_any AS raw_dopamine_any_0_12h,
       q12.raw_epinephrine_any AS raw_epinephrine_any_0_12h,
       q12.raw_norepinephrine_any AS raw_norepinephrine_any_0_12h,
       q12.raw_phenylephrine_any AS raw_phenylephrine_any_0_12h,
       q12.raw_vasopressin_any AS raw_vasopressin_any_0_12h,
       q12.niv_raw_derived_pattern AS niv_raw_derived_pattern_0_12h,
       q12.niv_upstream_derived_pattern AS niv_upstream_derived_pattern_0_12h,
       q12.vaso_raw_derived_pattern AS vaso_raw_derived_pattern_0_12h,
       q12.imv_without_recorded_niv AS imv_without_recorded_niv_0_12h,
       q24.raw_resp_chart_time_n AS raw_resp_chart_time_n_0_24h,
       q24.upstream_resp_time_n AS upstream_resp_time_n_0_24h,
       q24.raw_niv_device_any AS raw_niv_device_any_0_24h,
       q24.raw_niv_hamilton_mode_any AS raw_niv_hamilton_mode_any_0_24h,
       q24.raw_niv_core_any AS raw_niv_core_any_0_24h,
       q24.raw_niv_core_time_n AS raw_niv_core_time_n_0_24h,
       q24.raw_niv_core_first_time AS raw_niv_core_first_time_0_24h,
       q24.raw_niv_core_last_time AS raw_niv_core_last_time_0_24h,
       q24.raw_niv_extra_label_any AS raw_niv_extra_label_any_0_24h,
       q24.raw_bipap_flow_any AS raw_bipap_flow_any_0_24h,
       q24.raw_ett_device_any AS raw_ett_device_any_0_24h,
       q24.raw_trach_device_any AS raw_trach_device_any_0_24h,
       q24.raw_niv_labels AS raw_niv_labels_0_24h,
       q24.upstream_niv_core_any AS upstream_niv_core_any_0_24h,
       q24.upstream_niv_core_time_n AS upstream_niv_core_time_n_0_24h,
       q24.upstream_niv_priority_conflict_time_n AS upstream_niv_priority_conflict_time_n_0_24h,
       q24.upstream_niv_unopposed_time_n AS upstream_niv_unopposed_time_n_0_24h,
       q24.raw_niv_no_upstream_core_time_n AS raw_niv_no_upstream_core_time_n_0_24h,
       q24.raw_niv_outside_interval_time_n AS raw_niv_outside_interval_time_n_0_24h,
       q24.raw_niv_during_derived_imv_trach_time_n AS raw_niv_during_derived_imv_trach_time_n_0_24h,
       q24.upstream_niv_unopposed_outside_interval_time_n AS upstream_niv_unopposed_outside_interval_time_n_0_24h,
       q24.raw_vaso_candidate_n AS raw_vaso_candidate_n_0_24h,
       q24.raw_vaso_positive_rate_n AS raw_vaso_positive_rate_n_0_24h,
       q24.raw_vaso_positive_rate_any AS raw_vaso_positive_rate_any_0_24h,
       q24.raw_vaso_infusion_any AS raw_vaso_infusion_any_0_24h,
       q24.raw_vaso_excluded_status_positive_n AS raw_vaso_excluded_status_positive_n_0_24h,
       q24.raw_vaso_bad_duration_positive_n AS raw_vaso_bad_duration_positive_n_0_24h,
       q24.raw_dopamine_any AS raw_dopamine_any_0_24h,
       q24.raw_epinephrine_any AS raw_epinephrine_any_0_24h,
       q24.raw_norepinephrine_any AS raw_norepinephrine_any_0_24h,
       q24.raw_phenylephrine_any AS raw_phenylephrine_any_0_24h,
       q24.raw_vasopressin_any AS raw_vasopressin_any_0_24h,
       q24.niv_raw_derived_pattern AS niv_raw_derived_pattern_0_24h,
       q24.niv_upstream_derived_pattern AS niv_upstream_derived_pattern_0_24h,
       q24.vaso_raw_derived_pattern AS vaso_raw_derived_pattern_0_24h,
       q24.imv_without_recorded_niv AS imv_without_recorded_niv_0_24h
FROM tmp_gcs24_cohort AS c
JOIN tmp_gcs24_final AS g ON g.stay_id = c.stay_id
JOIN tmp_mimic_e_by_cutoff AS w6 ON w6.stay_id = c.stay_id AND w6.h = 6
JOIN tmp_mimic_e_by_cutoff AS w12 ON w12.stay_id = c.stay_id AND w12.h = 12
JOIN tmp_mimic_e_by_cutoff AS w24 ON w24.stay_id = c.stay_id AND w24.h = 24
JOIN tmp_mimic_e_source_qc AS q6 ON q6.stay_id = c.stay_id AND q6.h = 6
JOIN tmp_mimic_e_source_qc AS q12 ON q12.stay_id = c.stay_id AND q12.h = 12
JOIN tmp_mimic_e_source_qc AS q24 ON q24.stay_id = c.stay_id AND q24.h = 24
CROSS JOIN dictionary_qc AS d
CROSS JOIN source_dictionary_qc AS sd;
CREATE UNIQUE INDEX tmp_mimic_e_final_idx ON tmp_mimic_e_final (stay_id);

-- Original E intermediate materialization complete; final unified export follows.


-- MODULE E1: original NIV source QC (shared cohort; original Q1-Q3 unchanged).
-- STEP Q1. Raw records needed for the exact E-v2 definition and oxygen_delivery
-- audit. Include all records of the same subject and charttime (even if another
-- stay or NULL stay), because published oxygen_delivery joins by subject/time.
-- For E-v2 raw NIV candidates, still require the original same-stay/hadm rule.
CREATE TEMP TABLE tmp_nivqc_chart ON COMMIT PRESERVE ROWS AS
SELECT c.stay_id AS cohort_stay_id, c.subject_id, c.hadm_id AS cohort_hadm_id,
       ce.stay_id AS source_stay_id, ce.hadm_id AS source_hadm_id,
       ce.charttime, ce.storetime, ce.itemid, ce.value, ce.valuenum,
       LOWER(BTRIM(COALESCE(ce.value, ''))) AS e_norm,
       LOWER(BTRIM(REGEXP_REPLACE(COALESCE(ce.value,''), '[[:space:]]+', ' ', 'g'))) AS ws_norm
FROM tmp_gcs24_cohort AS c
JOIN mimiciv_icu.chartevents AS ce
  ON ce.subject_id = c.subject_id
 AND ce.charttime BETWEEN c.icu_intime AND c.landmark_time_24h
 AND ce.itemid IN (226732,229314,223834,227582,227287);
CREATE INDEX tmp_nivqc_chart_idx ON tmp_nivqc_chart (cohort_stay_id,charttime,itemid);
ANALYZE tmp_nivqc_chart;

-- STEP Q2. Distinct charttime audit. No treatment status is reclassified.
CREATE TEMP TABLE tmp_nivqc_time ON COMMIT PRESERVE ROWS AS
WITH raw AS (
    SELECT cohort_stay_id AS stay_id, charttime,
           MAX((itemid=226732 AND e_norm IN ('bipap mask','cpap mask'))::int) AS raw_device,
           MAX((itemid=229314 AND e_norm IN ('duopap','niv','niv-st'))::int) AS raw_mode,
           STRING_AGG(DISTINCT itemid::text || ':' || QUOTE_LITERAL(value) ||
                      ' [len=' || LENGTH(value)::text || ']', ' | ')
              FILTER (WHERE (itemid=226732 AND e_norm IN ('bipap mask','cpap mask'))
                         OR (itemid=229314 AND e_norm IN ('duopap','niv','niv-st'))) AS raw_labels
    FROM tmp_nivqc_chart
    WHERE source_stay_id=cohort_stay_id AND source_hadm_id=cohort_hadm_id
      AND itemid IN (226732,229314)
    GROUP BY cohort_stay_id,charttime
    HAVING BOOL_OR((itemid=226732 AND e_norm IN ('bipap mask','cpap mask'))
                OR (itemid=229314 AND e_norm IN ('duopap','niv','niv-st')))
), flow AS (
    SELECT cohort_stay_id AS stay_id, charttime,
           COUNT(*) AS flow_record_n,
           COUNT(*) FILTER (WHERE value IS NOT NULL) AS flow_eligible_n,
           COUNT(*) FILTER (WHERE value IS NOT NULL AND source_stay_id=cohort_stay_id) AS flow_eligible_same_stay_n,
           COUNT(*) FILTER (WHERE value IS NOT NULL AND itemid=223834) AS flow_223834_n,
           COUNT(*) FILTER (WHERE value IS NOT NULL AND itemid=227582) AS flow_227582_n,
           COUNT(*) FILTER (WHERE value IS NOT NULL AND itemid=227287) AS flow_227287_n,
           COUNT(*) FILTER (WHERE value IS NOT NULL AND valuenum IS NOT NULL) AS flow_numeric_n
    FROM tmp_nivqc_chart
    WHERE itemid IN (223834,227582,227287)
    GROUP BY cohort_stay_id,charttime
), ranked_device AS (
    SELECT cohort_stay_id AS stay_id, charttime, value, ws_norm,
           ROW_NUMBER() OVER (PARTITION BY subject_id,charttime,itemid
                              ORDER BY storetime DESC NULLS LAST, value DESC NULLS LAST) AS device_rn
    FROM tmp_nivqc_chart
    WHERE itemid=226732
), rank_check AS (
    SELECT stay_id,charttime,
           COUNT(*) AS device_rows_n,
           MAX((device_rn<=4 AND ws_norm IN ('bipap mask','cpap mask'))::int) AS niv_top4_normalized,
           MAX(CASE WHEN device_rn<=4 AND value IN ('Bipap mask ','CPAP mask ') THEN 1 ELSE 0 END) AS niv_top4_exact
    FROM ranked_device GROUP BY stay_id,charttime
), od AS (
    SELECT c.stay_id,o.charttime,1 AS od_present,
           MAX(CASE WHEN d.label IN ('Bipap mask ','CPAP mask ') THEN 1 ELSE 0 END) AS od_exact,
           MAX((d.norm IN ('bipap mask','cpap mask'))::int) AS od_normalized,
           STRING_AGG(DISTINCT QUOTE_LITERAL(d.label) || ' [len=' || LENGTH(d.label)::text || ']', ' | ')
               FILTER (WHERE d.norm IN ('bipap mask','cpap mask')) AS od_niv_labels,
           STRING_AGG(DISTINCT QUOTE_LITERAL(d.label) || ' [len=' || LENGTH(d.label)::text || ']', ' | ')
               AS od_all_labels
    FROM tmp_gcs24_cohort AS c
    JOIN mimiciv_derived.oxygen_delivery AS o ON o.stay_id=c.stay_id
     AND o.charttime BETWEEN c.icu_intime AND c.landmark_time_24h
    CROSS JOIN LATERAL (VALUES (o.o2_delivery_device_1),(o.o2_delivery_device_2),
                               (o.o2_delivery_device_3),(o.o2_delivery_device_4)) AS x(label)
    CROSS JOIN LATERAL (SELECT x.label,
           LOWER(BTRIM(REGEXP_REPLACE(COALESCE(x.label,''),'[[:space:]]+',' ','g'))) AS norm) AS d
    GROUP BY c.stay_id,o.charttime
), vs AS (
    SELECT c.stay_id,v.charttime,1 AS vs_present,
           MAX(CASE WHEN v.ventilator_mode_hamilton IN ('DuoPaP','NIV','NIV-ST') THEN 1 ELSE 0 END) AS vs_exact,
           MAX((LOWER(BTRIM(REGEXP_REPLACE(COALESCE(v.ventilator_mode_hamilton,''),'[[:space:]]+',' ','g')))
                IN ('duopap','niv','niv-st'))::int) AS vs_normalized,
           STRING_AGG(DISTINCT QUOTE_LITERAL(v.ventilator_mode_hamilton) ||
                      ' [len=' || LENGTH(v.ventilator_mode_hamilton)::text || ']', ' | ') AS vs_labels
    FROM tmp_gcs24_cohort AS c
    JOIN mimiciv_derived.ventilator_setting AS v ON v.stay_id=c.stay_id
     AND v.charttime BETWEEN c.icu_intime AND c.landmark_time_24h
    GROUP BY c.stay_id,v.charttime
), times AS (
    SELECT stay_id,charttime FROM raw
    UNION SELECT stay_id,charttime FROM od WHERE od_normalized=1
    UNION SELECT stay_id,charttime FROM vs WHERE vs_normalized=1
), base AS (
    SELECT t.stay_id,t.charttime,c.icu_intime,c.subject_id,
           COALESCE(r.raw_device,0) AS raw_device,COALESCE(r.raw_mode,0) AS raw_mode,r.raw_labels,
           COALESCE(o.od_present,0) AS od_present,COALESCE(o.od_exact,0) AS od_exact,
           COALESCE(o.od_normalized,0) AS od_normalized,o.od_niv_labels,o.od_all_labels,
           COALESCE(v.vs_present,0) AS vs_present,COALESCE(v.vs_exact,0) AS vs_exact,
           COALESCE(v.vs_normalized,0) AS vs_normalized,v.vs_labels,
           COALESCE(f.flow_record_n,0) AS flow_record_n,COALESCE(f.flow_eligible_n,0) AS flow_eligible_n,
           COALESCE(f.flow_eligible_same_stay_n,0) AS flow_eligible_same_stay_n,
           COALESCE(f.flow_223834_n,0) AS flow_223834_n,COALESCE(f.flow_227582_n,0) AS flow_227582_n,
           COALESCE(f.flow_227287_n,0) AS flow_227287_n,COALESCE(f.flow_numeric_n,0) AS flow_numeric_n,
           COALESCE(k.device_rows_n,0) AS device_rows_n,
           COALESCE(k.niv_top4_normalized,0) AS niv_top4_normalized,
           COALESCE(k.niv_top4_exact,0) AS niv_top4_exact,
           CASE WHEN r.raw_device=1 AND COALESCE(o.od_present,0)=0 AND EXISTS (
               SELECT 1 FROM mimiciv_derived.oxygen_delivery AS other
               WHERE other.subject_id=c.subject_id AND other.charttime=t.charttime
                 AND other.stay_id IS DISTINCT FROM t.stay_id
           ) THEN 1 ELSE 0 END AS od_other_stay
    FROM times AS t
    JOIN tmp_gcs24_cohort AS c USING(stay_id)
    LEFT JOIN raw AS r USING(stay_id,charttime)
    LEFT JOIN flow AS f USING(stay_id,charttime)
    LEFT JOIN rank_check AS k USING(stay_id,charttime)
    LEFT JOIN od AS o USING(stay_id,charttime)
    LEFT JOIN vs AS v USING(stay_id,charttime)
)
SELECT b.*,
       GREATEST(raw_device,raw_mode) AS raw_core,
       GREATEST(od_exact,vs_exact) AS upstream_exact,
       GREATEST(od_normalized,vs_normalized) AS upstream_normalized,
       CASE WHEN raw_device=0 THEN NULL
            WHEN od_exact=1 THEN '01_exact_device_retained'
            WHEN od_normalized=1 THEN '02_normalized_only_device_retained'
            WHEN od_present=0 AND od_other_stay=1 THEN '03_od_other_stay_or_null_stay'
            WHEN od_present=0 AND flow_eligible_n=0 THEN '04_no_eligible_flow_and_no_od'
            WHEN od_present=0 THEN '05_eligible_flow_but_no_od'
            WHEN flow_eligible_n=0 THEN '06_od_present_no_match_no_eligible_flow'
            WHEN niv_top4_normalized=0 THEN '07_od_present_no_match_niv_outside_top4'
            ELSE '08_od_present_no_match_despite_flow_and_top4' END AS device_reason
FROM base AS b;
CREATE UNIQUE INDEX tmp_nivqc_time_idx ON tmp_nivqc_time(stay_id,charttime);
ANALYZE tmp_nivqc_time;

-- STEP Q3. A single result set. Exact E-v2 raw/upstream/derived rates are
-- reproduced for 6,12,24h. More detailed QC is reported for 6 and 24h.
-- The mutually exclusive device reasons refer ONLY to raw_device timestamps.
-- Multiple device reasons may occur in the same patient.
CREATE TEMP TABLE tmp_nivqc_final ON COMMIT PRESERVE ROWS AS
WITH cutoffs AS (
    SELECT c.stay_id,c.icu_intime,h.h,
           c.icu_intime+h.h*INTERVAL '1 hour' AS cutoff
    FROM tmp_gcs24_cohort AS c CROSS JOIN (VALUES (6),(12),(24)) AS h(h)
), per_cutoff AS (
    SELECT w.stay_id,w.h,q.*,
           (EXISTS(SELECT 1 FROM mimiciv_derived.ventilation AS v
                   WHERE v.stay_id=w.stay_id AND v.ventilation_status='NonInvasiveVent'
                     AND v.starttime<=w.cutoff
                     AND COALESCE(v.endtime,w.cutoff+INTERVAL '1 second')>w.icu_intime))::int AS derived_niv_any
    FROM cutoffs AS w
    LEFT JOIN LATERAL (
        SELECT
            (COUNT(*) FILTER (WHERE a.raw_core=1)>0)::int AS raw_core_any,
            (COUNT(*) FILTER (WHERE a.raw_device=1)>0)::int AS raw_device_any,
            (COUNT(*) FILTER (WHERE a.raw_mode=1)>0)::int AS raw_mode_any,
            (COUNT(*) FILTER (WHERE a.upstream_exact=1)>0)::int AS upstream_exact_any,
            (COUNT(*) FILTER (WHERE a.upstream_normalized=1)>0)::int AS upstream_normalized_any,
            (COUNT(*) FILTER (WHERE a.upstream_normalized=1)>0 AND COUNT(*) FILTER (WHERE a.upstream_exact=1)=0)::int AS normalized_only_patient,
            COUNT(*) FILTER (WHERE a.raw_core=1 AND a.upstream_exact=0) AS raw_no_exact_upstream_time_n,
            COUNT(*) FILTER (WHERE a.raw_core=1 AND a.upstream_normalized=0) AS raw_no_normalized_upstream_time_n,
            COUNT(*) FILTER (WHERE a.raw_device=1) AS raw_device_time_n,
            COUNT(*) FILTER (WHERE a.raw_device=1 AND a.flow_record_n=0) AS raw_device_no_flow_record_time_n,
            COUNT(*) FILTER (WHERE a.raw_device=1 AND a.flow_record_n>0 AND a.flow_eligible_n=0) AS dev_flow_records_all_value_null_n,
            COUNT(*) FILTER (WHERE a.raw_device=1 AND a.flow_eligible_n>0) AS raw_device_eligible_flow_time_n,
            COUNT(*) FILTER (WHERE a.raw_device=1 AND a.flow_eligible_n>0 AND a.flow_eligible_same_stay_n=0) AS dev_eligible_flow_other_stay_only_n,
            COUNT(*) FILTER (WHERE a.raw_device=1 AND a.flow_223834_n>0) AS raw_device_223834_time_n,
            COUNT(*) FILTER (WHERE a.raw_device=1 AND a.flow_227582_n>0) AS raw_device_227582_time_n,
            COUNT(*) FILTER (WHERE a.raw_device=1 AND a.flow_227287_n>0) AS raw_device_227287_time_n,
            COUNT(*) FILTER (WHERE a.raw_device=1 AND a.flow_eligible_n>0 AND a.flow_numeric_n=0) AS dev_eligible_flow_no_numeric_n,
            COUNT(*) FILTER (WHERE a.raw_mode=1) AS raw_mode_time_n,
            COUNT(*) FILTER (WHERE a.raw_mode=1 AND a.vs_exact=0) AS raw_mode_no_exact_time_n,
            COUNT(*) FILTER (WHERE a.raw_mode=1 AND a.vs_normalized=0) AS raw_mode_no_normalized_time_n,
            COUNT(*) FILTER (WHERE a.od_normalized=1 AND a.od_exact=0) AS od_format_only_time_n,
            COUNT(*) FILTER (WHERE a.vs_normalized=1 AND a.vs_exact=0) AS vs_format_only_time_n,
            STRING_AGG(DISTINCT a.raw_labels, ' || ') AS raw_labels,
            STRING_AGG(DISTINCT a.od_niv_labels, ' || ') FILTER (WHERE a.od_normalized=1 AND a.od_exact=0) AS od_format_only_labels,
            STRING_AGG(DISTINCT a.vs_labels, ' || ') FILTER (WHERE a.vs_normalized=1 AND a.vs_exact=0) AS vs_format_only_labels,
            STRING_AGG(DISTINCT a.od_all_labels, ' || ') FILTER (WHERE a.raw_device=1 AND a.od_present=1 AND a.od_normalized=0) AS od_unmatched_device_labels,
            COUNT(*) FILTER (WHERE a.device_reason='01_exact_device_retained') AS reason_01_exact_device_retained_n,
            COUNT(*) FILTER (WHERE a.device_reason='02_normalized_only_device_retained') AS reason_02_normalized_only_device_retained_n,
            COUNT(*) FILTER (WHERE a.device_reason='03_od_other_stay_or_null_stay') AS reason_03_od_other_stay_or_null_stay_n,
            COUNT(*) FILTER (WHERE a.device_reason='04_no_eligible_flow_and_no_od') AS reason_04_no_eligible_flow_and_no_od_n,
            COUNT(*) FILTER (WHERE a.device_reason='05_eligible_flow_but_no_od') AS reason_05_eligible_flow_but_no_od_n,
            COUNT(*) FILTER (WHERE a.device_reason='06_od_present_no_match_no_eligible_flow') AS reason_06_od_present_no_match_no_eligible_flow_n,
            COUNT(*) FILTER (WHERE a.device_reason='07_od_present_no_match_niv_outside_top4') AS reason_07_od_present_no_match_niv_outside_top4_n,
            COUNT(*) FILTER (WHERE a.device_reason='08_od_present_no_match_despite_flow_and_top4') AS reason_08_od_no_match_flow_and_top4_n
        FROM tmp_nivqc_time AS a
        WHERE a.stay_id=w.stay_id AND a.charttime<=w.cutoff
    ) AS q ON TRUE
)
SELECT c.subject_id,c.hadm_id,c.stay_id,
       q6.raw_core_any AS raw_core_any_0_6h,
       q6.raw_device_any AS raw_device_any_0_6h,
       q6.raw_mode_any AS raw_mode_any_0_6h,
       q6.upstream_exact_any AS upstream_exact_any_0_6h,
       q6.upstream_normalized_any AS upstream_normalized_any_0_6h,
       q6.normalized_only_patient AS normalized_only_patient_0_6h,
       q6.raw_no_exact_upstream_time_n AS raw_no_exact_upstream_time_n_0_6h,
       q6.raw_no_normalized_upstream_time_n AS raw_no_normalized_upstream_time_n_0_6h,
       q6.raw_device_time_n AS raw_device_time_n_0_6h,
       q6.raw_device_no_flow_record_time_n AS raw_device_no_flow_record_time_n_0_6h,
       q6.dev_flow_records_all_value_null_n AS dev_flow_records_all_value_null_n_0_6h,
       q6.raw_device_eligible_flow_time_n AS raw_device_eligible_flow_time_n_0_6h,
       q6.dev_eligible_flow_other_stay_only_n AS dev_eligible_flow_other_stay_only_n_0_6h,
       q6.raw_device_223834_time_n AS raw_device_223834_time_n_0_6h,
       q6.raw_device_227582_time_n AS raw_device_227582_time_n_0_6h,
       q6.raw_device_227287_time_n AS raw_device_227287_time_n_0_6h,
       q6.dev_eligible_flow_no_numeric_n AS dev_eligible_flow_no_numeric_n_0_6h,
       q6.raw_mode_time_n AS raw_mode_time_n_0_6h,
       q6.raw_mode_no_exact_time_n AS raw_mode_no_exact_time_n_0_6h,
       q6.raw_mode_no_normalized_time_n AS raw_mode_no_normalized_time_n_0_6h,
       q6.od_format_only_time_n AS od_format_only_time_n_0_6h,
       q6.vs_format_only_time_n AS vs_format_only_time_n_0_6h,
       q6.raw_labels AS raw_labels_0_6h,
       q6.od_format_only_labels AS od_format_only_labels_0_6h,
       q6.vs_format_only_labels AS vs_format_only_labels_0_6h,
       q6.od_unmatched_device_labels AS od_unmatched_device_labels_0_6h,
       q6.reason_01_exact_device_retained_n AS reason_01_exact_device_retained_n_0_6h,
       q6.reason_02_normalized_only_device_retained_n AS reason_02_normalized_only_device_retained_n_0_6h,
       q6.reason_03_od_other_stay_or_null_stay_n AS reason_03_od_other_stay_or_null_stay_n_0_6h,
       q6.reason_04_no_eligible_flow_and_no_od_n AS reason_04_no_eligible_flow_and_no_od_n_0_6h,
       q6.reason_05_eligible_flow_but_no_od_n AS reason_05_eligible_flow_but_no_od_n_0_6h,
       q6.reason_06_od_present_no_match_no_eligible_flow_n AS reason_06_od_present_no_match_no_eligible_flow_n_0_6h,
       q6.reason_07_od_present_no_match_niv_outside_top4_n AS reason_07_od_present_no_match_niv_outside_top4_n_0_6h,
       q6.reason_08_od_no_match_flow_and_top4_n AS reason_08_od_no_match_flow_and_top4_n_0_6h,
       q6.derived_niv_any AS derived_niv_any_0_6h,
       q6.raw_device_time_n - (q6.reason_01_exact_device_retained_n + q6.reason_02_normalized_only_device_retained_n + q6.reason_03_od_other_stay_or_null_stay_n + q6.reason_04_no_eligible_flow_and_no_od_n + q6.reason_05_eligible_flow_but_no_od_n + q6.reason_06_od_present_no_match_no_eligible_flow_n + q6.reason_07_od_present_no_match_niv_outside_top4_n + q6.reason_08_od_no_match_flow_and_top4_n) AS device_reason_balance_0_6h,
       q12.raw_core_any AS raw_core_any_0_12h,
       q12.raw_device_any AS raw_device_any_0_12h,
       q12.raw_mode_any AS raw_mode_any_0_12h,
       q12.upstream_exact_any AS upstream_exact_any_0_12h,
       q12.upstream_normalized_any AS upstream_normalized_any_0_12h,
       q12.normalized_only_patient AS normalized_only_patient_0_12h,
       q12.raw_no_exact_upstream_time_n AS raw_no_exact_upstream_time_n_0_12h,
       q12.raw_no_normalized_upstream_time_n AS raw_no_normalized_upstream_time_n_0_12h,
       q12.derived_niv_any AS derived_niv_any_0_12h,
       q24.raw_core_any AS raw_core_any_0_24h,
       q24.raw_device_any AS raw_device_any_0_24h,
       q24.raw_mode_any AS raw_mode_any_0_24h,
       q24.upstream_exact_any AS upstream_exact_any_0_24h,
       q24.upstream_normalized_any AS upstream_normalized_any_0_24h,
       q24.normalized_only_patient AS normalized_only_patient_0_24h,
       q24.raw_no_exact_upstream_time_n AS raw_no_exact_upstream_time_n_0_24h,
       q24.raw_no_normalized_upstream_time_n AS raw_no_normalized_upstream_time_n_0_24h,
       q24.raw_device_time_n AS raw_device_time_n_0_24h,
       q24.raw_device_no_flow_record_time_n AS raw_device_no_flow_record_time_n_0_24h,
       q24.dev_flow_records_all_value_null_n AS dev_flow_records_all_value_null_n_0_24h,
       q24.raw_device_eligible_flow_time_n AS raw_device_eligible_flow_time_n_0_24h,
       q24.dev_eligible_flow_other_stay_only_n AS dev_eligible_flow_other_stay_only_n_0_24h,
       q24.raw_device_223834_time_n AS raw_device_223834_time_n_0_24h,
       q24.raw_device_227582_time_n AS raw_device_227582_time_n_0_24h,
       q24.raw_device_227287_time_n AS raw_device_227287_time_n_0_24h,
       q24.dev_eligible_flow_no_numeric_n AS dev_eligible_flow_no_numeric_n_0_24h,
       q24.raw_mode_time_n AS raw_mode_time_n_0_24h,
       q24.raw_mode_no_exact_time_n AS raw_mode_no_exact_time_n_0_24h,
       q24.raw_mode_no_normalized_time_n AS raw_mode_no_normalized_time_n_0_24h,
       q24.od_format_only_time_n AS od_format_only_time_n_0_24h,
       q24.vs_format_only_time_n AS vs_format_only_time_n_0_24h,
       q24.raw_labels AS raw_labels_0_24h,
       q24.od_format_only_labels AS od_format_only_labels_0_24h,
       q24.vs_format_only_labels AS vs_format_only_labels_0_24h,
       q24.od_unmatched_device_labels AS od_unmatched_device_labels_0_24h,
       q24.reason_01_exact_device_retained_n AS reason_01_exact_device_retained_n_0_24h,
       q24.reason_02_normalized_only_device_retained_n AS reason_02_normalized_only_device_retained_n_0_24h,
       q24.reason_03_od_other_stay_or_null_stay_n AS reason_03_od_other_stay_or_null_stay_n_0_24h,
       q24.reason_04_no_eligible_flow_and_no_od_n AS reason_04_no_eligible_flow_and_no_od_n_0_24h,
       q24.reason_05_eligible_flow_but_no_od_n AS reason_05_eligible_flow_but_no_od_n_0_24h,
       q24.reason_06_od_present_no_match_no_eligible_flow_n AS reason_06_od_present_no_match_no_eligible_flow_n_0_24h,
       q24.reason_07_od_present_no_match_niv_outside_top4_n AS reason_07_od_present_no_match_niv_outside_top4_n_0_24h,
       q24.reason_08_od_no_match_flow_and_top4_n AS reason_08_od_no_match_flow_and_top4_n_0_24h,
       q24.derived_niv_any AS derived_niv_any_0_24h,
       q24.raw_device_time_n - (q24.reason_01_exact_device_retained_n + q24.reason_02_normalized_only_device_retained_n + q24.reason_03_od_other_stay_or_null_stay_n + q24.reason_04_no_eligible_flow_and_no_od_n + q24.reason_05_eligible_flow_but_no_od_n + q24.reason_06_od_present_no_match_no_eligible_flow_n + q24.reason_07_od_present_no_match_niv_outside_top4_n + q24.reason_08_od_no_match_flow_and_top4_n) AS device_reason_balance_0_24h
FROM tmp_gcs24_cohort AS c
JOIN per_cutoff AS q6 ON q6.stay_id=c.stay_id AND q6.h=6
JOIN per_cutoff AS q12 ON q12.stay_id=c.stay_id AND q12.h=12
JOIN per_cutoff AS q24 ON q24.stay_id=c.stay_id AND q24.h=24;
CREATE UNIQUE INDEX tmp_nivqc_final_idx ON tmp_nivqc_final(stay_id);

-- NIV audit intermediate materialization complete.


-- MODULE E2: original IMV source and timing QC (shared cohort; Q1-Q5 unchanged).
-- STEP Q1. Reproduce original full-stay derived interval definition.
CREATE TEMP TABLE tmp_imvqc_vent ON COMMIT PRESERVE ROWS AS
SELECT c.stay_id, v.starttime, v.endtime, v.ventilation_status
FROM tmp_gcs24_cohort c
JOIN mimiciv_derived.ventilation v
  ON v.stay_id = c.stay_id
 AND v.starttime <= c.landmark_time_24h
 AND COALESCE(v.endtime, c.landmark_time_24h + INTERVAL '1 second') > c.icu_intime
WHERE v.ventilation_status IN ('InvasiveVent','NonInvasiveVent','Tracheostomy',
                                'HFNC','SupplementalOxygen','None');
CREATE INDEX tmp_imvqc_vent_stay_idx ON tmp_imvqc_vent (stay_id,starttime,endtime);
ANALYZE tmp_imvqc_vent;

-- STEP Q2. Published upstream point-state classification, without interval creation.
-- Include same-stay pre-ICU observations if any, so a covering interval starting
-- before ICU admission can also be audited. Recency proxies remain post-admission.
-- Conflicting duplicate states at a single charttime are flagged as ambiguous.
CREATE TEMP TABLE tmp_imvqc_upstream ON COMMIT PRESERVE ROWS AS
WITH tm AS (
    SELECT c.stay_id, v.charttime
    FROM tmp_gcs24_cohort c
    JOIN mimiciv_derived.ventilator_setting v
      ON v.stay_id = c.stay_id AND v.charttime <= c.landmark_time_24h
    UNION
    SELECT c.stay_id, o.charttime
    FROM tmp_gcs24_cohort c
    JOIN mimiciv_derived.oxygen_delivery o
      ON o.stay_id = c.stay_id AND o.charttime <= c.landmark_time_24h
), classified AS (
    SELECT t.stay_id, t.charttime,
           CASE
             WHEN o.o2_delivery_device_1 IN ('Tracheostomy tube','Trach mask ')
               THEN 'Tracheostomy'
             WHEN o.o2_delivery_device_1 = 'Endotracheal tube'
               OR v.ventilator_mode IN (
               '(S) CMV', 'APRV', 'APRV/Biphasic+ApnPress', 'APRV/Biphasic+ApnVol',
               'APV (cmv)', 'Ambient', 'Apnea Ventilation', 'CMV',
               'CMV/ASSIST', 'CMV/ASSIST/AutoFlow', 'CMV/AutoFlow', 'CPAP/PPS',
               'CPAP/PSV', 'CPAP/PSV+Apn TCPL', 'CPAP/PSV+ApnPres', 'CPAP/PSV+ApnVol',
               'MMV', 'MMV/AutoFlow', 'MMV/PSV', 'MMV/PSV/AutoFlow',
               'P-CMV', 'PCV+', 'PCV+/PSV', 'PCV+Assist',
               'PRES/AC', 'PRVC/AC', 'PRVC/SIMV', 'PSV/SBT',
               'SIMV', 'SIMV/AutoFlow', 'SIMV/PRES', 'SIMV/PSV',
               'SIMV/PSV/AutoFlow', 'SIMV/VOL', 'SYNCHRON MASTER', 'SYNCHRON SLAVE',
               'VOL/AC'
               )
               OR v.ventilator_mode_hamilton IN (
               'APRV', 'APV (cmv)', 'Ambient', '(S) CMV',
               'P-CMV', 'SIMV', 'APV (simv)', 'P-SIMV',
               'VS', 'ASV'
               ) THEN 'InvasiveVent'
             WHEN o.o2_delivery_device_1 IN ('Bipap mask ','CPAP mask ')
               OR o.o2_delivery_device_2 IN ('Bipap mask ','CPAP mask ')
               OR o.o2_delivery_device_3 IN ('Bipap mask ','CPAP mask ')
               OR o.o2_delivery_device_4 IN ('Bipap mask ','CPAP mask ')
               OR v.ventilator_mode_hamilton IN ('DuoPaP','NIV','NIV-ST')
               THEN 'NonInvasiveVent'
             WHEN o.o2_delivery_device_1 = 'High flow nasal cannula' THEN 'HFNC'
             WHEN o.o2_delivery_device_1 IN ('Non-rebreather','Face tent','Aerosol-cool',
                 'Venti mask ','Medium conc mask ','Ultrasonic neb','Vapomist',
                 'Oxymizer','High flow neb','Nasal cannula') THEN 'SupplementalOxygen'
             WHEN o.o2_delivery_device_1 = 'None' THEN 'None'
             ELSE NULL
           END AS support_state
    FROM tm t
    LEFT JOIN mimiciv_derived.ventilator_setting v
      ON v.stay_id = t.stay_id AND v.charttime = t.charttime
    LEFT JOIN mimiciv_derived.oxygen_delivery o
      ON o.stay_id = t.stay_id AND o.charttime = t.charttime
)
SELECT stay_id, charttime,
       CASE WHEN COUNT(DISTINCT support_state) = 1 THEN MIN(support_state)
            WHEN COUNT(DISTINCT support_state) > 1 THEN 'Ambiguous'
            ELSE NULL END AS support_state,
       COUNT(DISTINCT support_state)::integer AS distinct_state_n
FROM classified
GROUP BY stay_id, charttime;
CREATE UNIQUE INDEX tmp_imvqc_upstream_idx ON tmp_imvqc_upstream (stay_id,charttime);
ANALYZE tmp_imvqc_upstream;

-- STEP Q3. Raw source evidence, not a definitive treatment classification.
-- 226732 device; 223849 standard mode; 229314 Hamilton mode.
-- A mode label or an endotracheal tube alone does not prove active IMV.
-- Retain charttime and earliest non-null storetime separately by evidence type.
CREATE TEMP TABLE tmp_imvqc_raw ON COMMIT PRESERVE ROWS AS
WITH classified AS (
    SELECT c.stay_id, ce.charttime, ce.storetime,
           (ce.itemid = 226732 AND ce.value = 'Endotracheal tube') AS ett,
           (ce.itemid = 226732 AND ce.value IN ('Tracheostomy tube','Trach mask ')) AS trach,
           ((ce.itemid = 223849 AND ce.value IN (
               '(S) CMV', 'APRV', 'APRV/Biphasic+ApnPress', 'APRV/Biphasic+ApnVol',
               'APV (cmv)', 'Ambient', 'Apnea Ventilation', 'CMV',
               'CMV/ASSIST', 'CMV/ASSIST/AutoFlow', 'CMV/AutoFlow', 'CPAP/PPS',
               'CPAP/PSV', 'CPAP/PSV+Apn TCPL', 'CPAP/PSV+ApnPres', 'CPAP/PSV+ApnVol',
               'MMV', 'MMV/AutoFlow', 'MMV/PSV', 'MMV/PSV/AutoFlow',
               'P-CMV', 'PCV+', 'PCV+/PSV', 'PCV+Assist',
               'PRES/AC', 'PRVC/AC', 'PRVC/SIMV', 'PSV/SBT',
               'SIMV', 'SIMV/AutoFlow', 'SIMV/PRES', 'SIMV/PSV',
               'SIMV/PSV/AutoFlow', 'SIMV/VOL', 'SYNCHRON MASTER', 'SYNCHRON SLAVE',
               'VOL/AC'
            )) OR (ce.itemid = 229314 AND ce.value IN (
               'APRV', 'APV (cmv)', 'Ambient', '(S) CMV',
               'P-CMV', 'SIMV', 'APV (simv)', 'P-SIMV',
               'VS', 'ASV'
            ))) AS invasive_mode
    FROM tmp_gcs24_cohort c
    JOIN mimiciv_icu.chartevents ce
      ON ce.stay_id = c.stay_id AND ce.hadm_id = c.hadm_id
     AND ce.charttime BETWEEN c.icu_intime AND c.landmark_time_24h
    WHERE ce.itemid IN (226732,223849,229314) AND ce.value IS NOT NULL
)
SELECT stay_id, charttime,
       BOOL_OR(ett) AS ett,
       BOOL_OR(trach) AS trach,
       BOOL_OR(invasive_mode) AS invasive_mode,
       MIN(storetime) FILTER (WHERE ett OR invasive_mode) AS earliest_evidence_storetime,
       BOOL_OR((ett OR invasive_mode) AND storetime IS NULL) AS evidence_storetime_missing
FROM classified
GROUP BY stay_id, charttime;
CREATE UNIQUE INDEX tmp_imvqc_raw_idx ON tmp_imvqc_raw (stay_id,charttime);
ANALYZE tmp_imvqc_raw;

-- STEP Q4. Two audit rows per original stay. Window-specific information only.
-- The interval endpoint itself can be later than the cutoff (original definition).
-- A recent-state proxy uses the last classified upstream time at/before cutoff;
-- stale/missing/ambiguous/tracheostomy stays NULL, not zero.
CREATE TEMP TABLE tmp_imvqc_window ON COMMIT PRESERVE ROWS AS
WITH cutoffs AS (
    SELECT c.stay_id, c.icu_intime, x.h, x.cutoff
    FROM tmp_gcs24_cohort c
    CROSS JOIN LATERAL (VALUES (12,c.landmark_time_12h),(24,c.landmark_time_24h)) AS x(h,cutoff)
), audit AS (
    SELECT c.stay_id, c.h, c.cutoff,
           (i.starttime IS NOT NULL)::integer AS original_imv_status,
           i.starttime AS original_imv_starttime, i.endtime AS original_imv_endtime,
           v.imv_covering_interval_n, v.trach_covering_interval_n,
           v.imv_ending_exactly_at_cutoff_n,
           CASE WHEN i.starttime IS NOT NULL THEN s.interval_imv_points_by_cutoff END AS interval_imv_points_by_cutoff,
           CASE WHEN i.starttime IS NOT NULL THEN s.interval_first_imv_point END AS interval_first_imv_point,
           CASE WHEN i.starttime IS NOT NULL THEN s.interval_last_imv_point END AS interval_last_imv_point,
           CASE WHEN i.starttime IS NOT NULL THEN (s.interval_imv_points_by_cutoff <= 1)::integer END AS interval_zero_or_one_point_qc,
           u.upstream_classified_time_n, u.upstream_imv_time_n, u.upstream_ambiguous_time_n,
           last_u.support_state AS last_upstream_state, last_u.charttime AS last_upstream_time,
           EXTRACT(EPOCH FROM (c.cutoff-last_u.charttime))/3600.0 AS last_upstream_age_h,
           r.raw_ett_time_n, r.raw_invasive_mode_time_n, r.raw_trach_time_n,
           r.raw_imv_evidence_time_n, r.raw_imv_evidence_last_time,
           r.raw_imv_evidence_prev2h_n, r.raw_imv_evidence_prev6h_n,
           r.raw_imv_evidence_stored_by_cutoff_n,
           r.raw_imv_evidence_storetime_missing_n,
           r.raw_imv_evidence_no_upstream_imv_n,
           r.raw_imv_evidence_outside_derived_imv_n
    FROM cutoffs c
    LEFT JOIN LATERAL (
        SELECT e.starttime,e.endtime
        FROM tmp_imvqc_vent e
        WHERE e.stay_id=c.stay_id AND e.ventilation_status='InvasiveVent'
          AND e.starttime<=c.cutoff
          AND COALESCE(e.endtime,c.cutoff+INTERVAL '1 second')>c.cutoff
        ORDER BY e.starttime DESC, e.endtime DESC NULLS LAST
        LIMIT 1
    ) i ON TRUE
    LEFT JOIN LATERAL (
        SELECT COUNT(*) FILTER (WHERE e.ventilation_status='InvasiveVent'
                    AND e.starttime<=c.cutoff AND COALESCE(e.endtime,c.cutoff+INTERVAL '1 second')>c.cutoff)::integer AS imv_covering_interval_n,
               COUNT(*) FILTER (WHERE e.ventilation_status='Tracheostomy'
                    AND e.starttime<=c.cutoff AND COALESCE(e.endtime,c.cutoff+INTERVAL '1 second')>c.cutoff)::integer AS trach_covering_interval_n,
               COUNT(*) FILTER (WHERE e.ventilation_status='InvasiveVent'
                    AND e.starttime<=c.cutoff AND e.endtime=c.cutoff)::integer AS imv_ending_exactly_at_cutoff_n
        FROM tmp_imvqc_vent e WHERE e.stay_id=c.stay_id
    ) v ON TRUE
    LEFT JOIN LATERAL (
        SELECT COUNT(*)::integer AS interval_imv_points_by_cutoff,
               MIN(a.charttime) AS interval_first_imv_point,
               MAX(a.charttime) AS interval_last_imv_point
        FROM tmp_imvqc_upstream a
        WHERE a.stay_id=c.stay_id AND a.support_state='InvasiveVent'
          AND a.charttime>=i.starttime AND a.charttime<=c.cutoff
    ) s ON TRUE
    LEFT JOIN LATERAL (
        SELECT COUNT(*) FILTER (WHERE a.support_state IS NOT NULL)::integer AS upstream_classified_time_n,
               COUNT(*) FILTER (WHERE a.support_state='InvasiveVent')::integer AS upstream_imv_time_n,
               COUNT(*) FILTER (WHERE a.support_state='Ambiguous')::integer AS upstream_ambiguous_time_n
        FROM tmp_imvqc_upstream a
        WHERE a.stay_id=c.stay_id AND a.charttime BETWEEN c.icu_intime AND c.cutoff
    ) u ON TRUE
    LEFT JOIN LATERAL (
        SELECT a.charttime,a.support_state
        FROM tmp_imvqc_upstream a
        WHERE a.stay_id=c.stay_id AND a.charttime BETWEEN c.icu_intime AND c.cutoff
          AND a.support_state IS NOT NULL
        ORDER BY a.charttime DESC LIMIT 1
    ) last_u ON TRUE
    LEFT JOIN LATERAL (
        SELECT COUNT(*) FILTER (WHERE a.ett)::integer AS raw_ett_time_n,
               COUNT(*) FILTER (WHERE a.invasive_mode)::integer AS raw_invasive_mode_time_n,
               COUNT(*) FILTER (WHERE a.trach)::integer AS raw_trach_time_n,
               COUNT(*) FILTER (WHERE a.ett OR a.invasive_mode)::integer AS raw_imv_evidence_time_n,
               MAX(a.charttime) FILTER (WHERE a.ett OR a.invasive_mode) AS raw_imv_evidence_last_time,
               COUNT(*) FILTER (WHERE (a.ett OR a.invasive_mode) AND a.charttime>=c.cutoff-INTERVAL '2 hours')::integer AS raw_imv_evidence_prev2h_n,
               COUNT(*) FILTER (WHERE (a.ett OR a.invasive_mode) AND a.charttime>=c.cutoff-INTERVAL '6 hours')::integer AS raw_imv_evidence_prev6h_n,
               COUNT(*) FILTER (WHERE (a.ett OR a.invasive_mode) AND a.earliest_evidence_storetime<=c.cutoff)::integer AS raw_imv_evidence_stored_by_cutoff_n,
               COUNT(*) FILTER (WHERE (a.ett OR a.invasive_mode) AND a.evidence_storetime_missing)::integer AS raw_imv_evidence_storetime_missing_n,
               COUNT(*) FILTER (WHERE (a.ett OR a.invasive_mode) AND b.support_state IS DISTINCT FROM 'InvasiveVent')::integer AS raw_imv_evidence_no_upstream_imv_n,
               COUNT(*) FILTER (WHERE (a.ett OR a.invasive_mode) AND NOT EXISTS (
                   SELECT 1 FROM tmp_imvqc_vent e
                   WHERE e.stay_id=a.stay_id AND e.ventilation_status='InvasiveVent'
                     AND e.starttime<=a.charttime AND COALESCE(e.endtime,a.charttime+INTERVAL '1 second')>=a.charttime
               ))::integer AS raw_imv_evidence_outside_derived_imv_n
        FROM tmp_imvqc_raw a
        LEFT JOIN tmp_imvqc_upstream b ON b.stay_id=a.stay_id AND b.charttime=a.charttime
        WHERE a.stay_id=c.stay_id AND a.charttime<=c.cutoff
    ) r ON TRUE
), proxy AS (
    SELECT a.*,
           CASE WHEN last_upstream_age_h BETWEEN 0 AND 2
                THEN CASE WHEN last_upstream_state='InvasiveVent' THEN 1
                          WHEN last_upstream_state IN ('NonInvasiveVent','HFNC','SupplementalOxygen','None') THEN 0 END
           END AS recent_state_imv_proxy_2h,
           CASE WHEN last_upstream_age_h BETWEEN 0 AND 6
                THEN CASE WHEN last_upstream_state='InvasiveVent' THEN 1
                          WHEN last_upstream_state IN ('NonInvasiveVent','HFNC','SupplementalOxygen','None') THEN 0 END
           END AS recent_state_imv_proxy_6h
    FROM audit a
)
SELECT p.*,
       (original_imv_status <> recent_state_imv_proxy_2h)::integer AS proxy_disagreement_2h,
       (original_imv_status <> recent_state_imv_proxy_6h)::integer AS proxy_disagreement_6h
FROM proxy p;
CREATE UNIQUE INDEX tmp_imvqc_window_idx ON tmp_imvqc_window (stay_id,h);
ANALYZE tmp_imvqc_window;

-- STEP Q5. Paired, one-row-per-stay output. No extra result sets.
CREATE TEMP TABLE tmp_imvqc_final ON COMMIT PRESERVE ROWS AS
SELECT c.subject_id,
       c.hadm_id,
       c.stay_id,
       c.icu_intime,
       COUNT(*) OVER ()::integer AS cohort_n_qc,
       w12.cutoff AS cutoff_12h,
       w12.original_imv_status AS original_imv_status_12h,
       w12.original_imv_starttime AS original_imv_starttime_12h,
       w12.original_imv_endtime AS original_imv_endtime_12h,
       w12.imv_covering_interval_n AS imv_covering_interval_n_12h,
       w12.trach_covering_interval_n AS trach_covering_interval_n_12h,
       w12.imv_ending_exactly_at_cutoff_n AS imv_ending_exactly_at_cutoff_n_12h,
       w12.interval_imv_points_by_cutoff AS interval_imv_points_by_cutoff_12h,
       w12.interval_first_imv_point AS interval_first_imv_point_12h,
       w12.interval_last_imv_point AS interval_last_imv_point_12h,
       w12.interval_zero_or_one_point_qc AS interval_zero_or_one_point_qc_12h,
       w12.upstream_classified_time_n AS upstream_classified_time_n_12h,
       w12.upstream_imv_time_n AS upstream_imv_time_n_12h,
       w12.upstream_ambiguous_time_n AS upstream_ambiguous_time_n_12h,
       w12.last_upstream_state AS last_upstream_state_12h,
       w12.last_upstream_time AS last_upstream_time_12h,
       w12.last_upstream_age_h AS last_upstream_age_h_12h,
       w12.raw_ett_time_n AS raw_ett_time_n_12h,
       w12.raw_invasive_mode_time_n AS raw_invasive_mode_time_n_12h,
       w12.raw_trach_time_n AS raw_trach_time_n_12h,
       w12.raw_imv_evidence_time_n AS raw_imv_evidence_time_n_12h,
       w12.raw_imv_evidence_last_time AS raw_imv_evidence_last_time_12h,
       w12.raw_imv_evidence_prev2h_n AS raw_imv_evidence_prev2h_n_12h,
       w12.raw_imv_evidence_prev6h_n AS raw_imv_evidence_prev6h_n_12h,
       w12.raw_imv_evidence_stored_by_cutoff_n AS raw_imv_evidence_stored_by_cutoff_n_12h,
       w12.raw_imv_evidence_storetime_missing_n AS raw_imv_evidence_storetime_missing_n_12h,
       w12.raw_imv_evidence_no_upstream_imv_n AS raw_imv_evidence_no_upstream_imv_n_12h,
       w12.raw_imv_evidence_outside_derived_imv_n AS raw_imv_evidence_outside_derived_imv_n_12h,
       w12.recent_state_imv_proxy_2h AS recent_state_imv_proxy_2h_12h,
       w12.recent_state_imv_proxy_6h AS recent_state_imv_proxy_6h_12h,
       w12.proxy_disagreement_2h AS proxy_disagreement_2h_12h,
       w12.proxy_disagreement_6h AS proxy_disagreement_6h_12h,
       w24.cutoff AS cutoff_24h,
       w24.original_imv_status AS original_imv_status_24h,
       w24.original_imv_starttime AS original_imv_starttime_24h,
       w24.original_imv_endtime AS original_imv_endtime_24h,
       w24.imv_covering_interval_n AS imv_covering_interval_n_24h,
       w24.trach_covering_interval_n AS trach_covering_interval_n_24h,
       w24.imv_ending_exactly_at_cutoff_n AS imv_ending_exactly_at_cutoff_n_24h,
       w24.interval_imv_points_by_cutoff AS interval_imv_points_by_cutoff_24h,
       w24.interval_first_imv_point AS interval_first_imv_point_24h,
       w24.interval_last_imv_point AS interval_last_imv_point_24h,
       w24.interval_zero_or_one_point_qc AS interval_zero_or_one_point_qc_24h,
       w24.upstream_classified_time_n AS upstream_classified_time_n_24h,
       w24.upstream_imv_time_n AS upstream_imv_time_n_24h,
       w24.upstream_ambiguous_time_n AS upstream_ambiguous_time_n_24h,
       w24.last_upstream_state AS last_upstream_state_24h,
       w24.last_upstream_time AS last_upstream_time_24h,
       w24.last_upstream_age_h AS last_upstream_age_h_24h,
       w24.raw_ett_time_n AS raw_ett_time_n_24h,
       w24.raw_invasive_mode_time_n AS raw_invasive_mode_time_n_24h,
       w24.raw_trach_time_n AS raw_trach_time_n_24h,
       w24.raw_imv_evidence_time_n AS raw_imv_evidence_time_n_24h,
       w24.raw_imv_evidence_last_time AS raw_imv_evidence_last_time_24h,
       w24.raw_imv_evidence_prev2h_n AS raw_imv_evidence_prev2h_n_24h,
       w24.raw_imv_evidence_prev6h_n AS raw_imv_evidence_prev6h_n_24h,
       w24.raw_imv_evidence_stored_by_cutoff_n AS raw_imv_evidence_stored_by_cutoff_n_24h,
       w24.raw_imv_evidence_storetime_missing_n AS raw_imv_evidence_storetime_missing_n_24h,
       w24.raw_imv_evidence_no_upstream_imv_n AS raw_imv_evidence_no_upstream_imv_n_24h,
       w24.raw_imv_evidence_outside_derived_imv_n AS raw_imv_evidence_outside_derived_imv_n_24h,
       w24.recent_state_imv_proxy_2h AS recent_state_imv_proxy_2h_24h,
       w24.recent_state_imv_proxy_6h AS recent_state_imv_proxy_6h_24h,
       w24.proxy_disagreement_2h AS proxy_disagreement_2h_24h,
       w24.proxy_disagreement_6h AS proxy_disagreement_6h_24h
FROM tmp_gcs24_cohort c
LEFT JOIN tmp_imvqc_window w12 ON w12.stay_id=c.stay_id AND w12.h=12
LEFT JOIN tmp_imvqc_window w24 ON w24.stay_id=c.stay_id AND w24.h=24;
CREATE UNIQUE INDEX tmp_imvqc_final_idx ON tmp_imvqc_final (stay_id);


-- ============================================================================
-- STEP S2. Supplementary Table S2: original index cohort (expected N=9111).
-- Original MIMIC-06 used any strict arterial record: UPPER(BTRIM(specimen))
-- = 'ART.' during [-12,+6] h, irrespective of complete pairing or acidosis.
-- Also audit complete paired ART. (normalized and exact) availability. Never
-- use tmp_gcs24_baseline here, because STEP 4 has already deleted non-acidotic
-- stays. Fixed early 0-6 h window is the original S2 convention; do not impose
-- 24-h survival or truncate at discharge. No new S2 inclusion/exclusion rules.
-- All source flags are evidence, not independently adjudicated treatment.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_s2_index ON COMMIT PRESERVE ROWS AS
WITH bg_flags AS (
    SELECT b.stay_id,
           COUNT(*) FILTER (WHERE UPPER(BTRIM(bg.specimen::text)) = 'ART.') AS art_n,
           COUNT(*) FILTER (WHERE UPPER(BTRIM(bg.specimen::text)) = 'ART.'
                               AND bg.ph IS NOT NULL AND bg.pco2 IS NOT NULL) AS paired_art_n
    FROM tmp_gcs24_basic AS b
    JOIN mimiciv_derived.bg AS bg
      ON bg.subject_id=b.subject_id AND bg.hadm_id=b.hadm_id
     AND bg.charttime BETWEEN b.icu_intime-INTERVAL '12 hours'
                          AND b.icu_intime+INTERVAL '6 hours'
    GROUP BY b.stay_id
), exact_pair AS (
    SELECT DISTINCT stay_id FROM tmp_gcs24_bg
)
SELECT b.subject_id,b.hadm_id,b.stay_id,b.icu_intime,
       b.icu_intime+INTERVAL '6 hours' AS cutoff,
       (COALESCE(f.art_n,0)>0)::integer AS has_art_bg,
       (COALESCE(f.paired_art_n,0)>0)::integer AS has_paired_art_bg,
       (p.stay_id IS NOT NULL)::integer AS has_exact_paired_art_bg
FROM tmp_gcs24_basic b
LEFT JOIN bg_flags f ON f.stay_id=b.stay_id
LEFT JOIN exact_pair p ON p.stay_id=b.stay_id;
CREATE UNIQUE INDEX tmp_mimic_e_s2_index_idx ON tmp_mimic_e_s2_index(stay_id);
ANALYZE tmp_mimic_e_s2_index;

-- Re-extract early respiratory support and pressor evidence for EVERY index
-- stay. Keep original S2 derived interval definitions exactly as MIMIC-06.
-- Direct raw NIV and exact upstream NIV match STEP 12B; positive and stricter
-- raw pressor definitions match STEP 12C. Aggregate each source separately to
-- avoid many-to-many joins across chart, ventilator, and drug records.
CREATE TEMP TABLE tmp_mimic_e_s2_patient ON COMMIT PRESERVE ROWS AS
WITH vent AS (
    SELECT b.stay_id,
           MAX(CASE WHEN v.ventilation_status='NonInvasiveVent' THEN 1 ELSE 0 END) AS niv_derived_any,
           MAX(CASE WHEN v.ventilation_status='InvasiveVent' THEN 1 ELSE 0 END) AS imv_any,
           MAX(CASE WHEN v.ventilation_status='InvasiveVent'
                     AND COALESCE(v.endtime,b.cutoff+INTERVAL '1 second')>b.cutoff
                    THEN 1 ELSE 0 END) AS imv_status
    FROM tmp_mimic_e_s2_index b
    JOIN mimiciv_derived.ventilation v ON v.stay_id=b.stay_id
      AND v.starttime<=b.cutoff
      AND COALESCE(v.endtime,b.cutoff+INTERVAL '1 second')>b.icu_intime
    WHERE v.ventilation_status IN ('NonInvasiveVent','InvasiveVent')
    GROUP BY b.stay_id
), raw_niv AS (
    SELECT b.stay_id,
           MAX((ce.itemid=226732 AND LOWER(BTRIM(COALESCE(ce.value,'')))
                                    IN ('bipap mask','cpap mask'))::integer) AS raw_device_any,
           MAX((ce.itemid=229314 AND LOWER(BTRIM(COALESCE(ce.value,'')))
                                    IN ('duopap','niv','niv-st'))::integer) AS raw_mode_any
    FROM tmp_mimic_e_s2_index b
    JOIN mimiciv_icu.chartevents ce ON ce.stay_id=b.stay_id
      AND ce.subject_id=b.subject_id AND ce.hadm_id=b.hadm_id
      AND ce.charttime BETWEEN b.icu_intime AND b.cutoff
      AND ce.itemid IN (226732,229314)
    GROUP BY b.stay_id
), od AS (
    SELECT b.stay_id,
           MAX(CASE WHEN o.o2_delivery_device_1 IN ('Bipap mask ','CPAP mask ')
                      OR o.o2_delivery_device_2 IN ('Bipap mask ','CPAP mask ')
                      OR o.o2_delivery_device_3 IN ('Bipap mask ','CPAP mask ')
                      OR o.o2_delivery_device_4 IN ('Bipap mask ','CPAP mask ')
                    THEN 1 ELSE 0 END) AS upstream_device_any
    FROM tmp_mimic_e_s2_index b
    JOIN mimiciv_derived.oxygen_delivery o ON o.stay_id=b.stay_id
      AND o.charttime BETWEEN b.icu_intime AND b.cutoff
    GROUP BY b.stay_id
), vs AS (
    SELECT b.stay_id,
           MAX(CASE WHEN v.ventilator_mode_hamilton IN ('DuoPaP','NIV','NIV-ST')
                    THEN 1 ELSE 0 END) AS upstream_mode_any
    FROM tmp_mimic_e_s2_index b
    JOIN mimiciv_derived.ventilator_setting v ON v.stay_id=b.stay_id
      AND v.charttime BETWEEN b.icu_intime AND b.cutoff
    GROUP BY b.stay_id
), vaso AS (
    SELECT b.stay_id,1::integer AS vaso_derived_any
    FROM tmp_mimic_e_s2_index b
    JOIN mimiciv_derived.vasoactive_agent v ON v.stay_id=b.stay_id
      AND v.starttime<=b.cutoff
      AND COALESCE(v.endtime,b.cutoff+INTERVAL '1 second')>b.icu_intime
    WHERE COALESCE(v.dopamine,0)>0 OR COALESCE(v.epinephrine,0)>0
       OR COALESCE(v.norepinephrine,0)>0 OR COALESCE(v.phenylephrine,0)>0
       OR COALESCE(v.vasopressin,0)>0
    GROUP BY b.stay_id
), raw_vaso AS (
    SELECT b.stay_id,
           MAX(CASE WHEN ie.rate>0 AND ie.rate<'Infinity'::double precision
                    THEN 1 ELSE 0 END) AS vaso_raw_positive_any,
           MAX(CASE WHEN ie.rate>0 AND ie.rate<'Infinity'::double precision
                      AND LOWER(BTRIM(COALESCE(ie.statusdescription,''))) NOT IN
                            ('rewritten','flushed','cancelled','canceled')
                      AND ie.endtime>ie.starttime+INTERVAL '1 minute'
                      AND LOWER(COALESCE(ie.ordercategorydescription,'')) NOT LIKE '%bolus%'
                      AND LOWER(COALESCE(ie.ordercategorydescription,'')) NOT LIKE '%push%'
                    THEN 1 ELSE 0 END) AS vaso_raw_infusion_any
    FROM tmp_mimic_e_s2_index b
    JOIN mimiciv_icu.inputevents ie ON ie.stay_id=b.stay_id
      AND ie.subject_id=b.subject_id AND ie.hadm_id=b.hadm_id
      AND ie.starttime<=b.cutoff
      AND COALESCE(ie.endtime,b.cutoff+INTERVAL '1 second')>b.icu_intime
    JOIN tmp_mimic_e_source_map m ON m.itemid=ie.itemid AND m.source_group='pressor'
    GROUP BY b.stay_id
), combined AS (
    SELECT b.*,COALESCE(v.niv_derived_any,0) AS niv_derived_any,
           COALESCE(v.imv_any,0) AS imv_any,COALESCE(v.imv_status,0) AS imv_status,
           COALESCE(r.raw_device_any,0) AS niv_raw_device_any,
           COALESCE(r.raw_mode_any,0) AS niv_raw_mode_any,
           GREATEST(COALESCE(r.raw_device_any,0),COALESCE(r.raw_mode_any,0)) AS niv_raw_core_any,
           GREATEST(COALESCE(o.upstream_device_any,0),COALESCE(s.upstream_mode_any,0)) AS niv_upstream_core_any,
           COALESCE(p.vaso_derived_any,0) AS vaso_derived_any,
           COALESCE(q.vaso_raw_positive_any,0) AS vaso_raw_positive_any,
           COALESCE(q.vaso_raw_infusion_any,0) AS vaso_raw_infusion_any
    FROM tmp_mimic_e_s2_index b
    LEFT JOIN vent v USING(stay_id)
    LEFT JOIN raw_niv r USING(stay_id)
    LEFT JOIN od o USING(stay_id)
    LEFT JOIN vs s USING(stay_id)
    LEFT JOIN vaso p USING(stay_id)
    LEFT JOIN raw_vaso q USING(stay_id)
)
SELECT c.*,
       GREATEST(niv_derived_any,niv_raw_core_any,niv_upstream_core_any) AS niv_documented_evidence_any,
       vaso_derived_any AS vaso_documented_evidence_any
FROM combined c;
CREATE UNIQUE INDEX tmp_mimic_e_s2_patient_idx ON tmp_mimic_e_s2_patient(stay_id);
ANALYZE tmp_mimic_e_s2_patient;

-- S2 counts are one row and repeated in the final 1009-row output.
-- Never sum s2_* columns across landmark patients. Group by any ART. record,
-- exactly as the original S2. If ART. vs complete-pair disagreement is nonzero,
-- do not silently switch grouping: investigate the actual group membership.
CREATE TEMP TABLE tmp_mimic_e_s2_summary ON COMMIT PRESERVE ROWS AS
WITH main_match AS (
    SELECT COUNT(*)::integer AS s2_main_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NULL)::integer AS s2_main_missing_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.has_art_bg<>1)::integer AS s2_main_no_art_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.has_exact_paired_art_bg<>1)::integer AS s2_main_no_exact_pair_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.niv_derived_any IS DISTINCT FROM e.niv_any_0_6h)::integer AS s2_main_derived_niv_mismatch_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.niv_raw_core_any IS DISTINCT FROM e.raw_niv_core_any_0_6h)::integer AS s2_main_raw_niv_mismatch_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.niv_upstream_core_any IS DISTINCT FROM e.upstream_niv_core_any_0_6h)::integer AS s2_main_upstream_niv_mismatch_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.imv_status IS DISTINCT FROM e.imv_status_6h)::integer AS s2_main_imv_status_mismatch_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.imv_any IS DISTINCT FROM e.imv_any_0_6h)::integer AS s2_main_imv_any_mismatch_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.vaso_derived_any IS DISTINCT FROM e.vasopressor_any_0_6h)::integer AS s2_main_derived_vaso_mismatch_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.vaso_raw_positive_any IS DISTINCT FROM e.raw_vaso_positive_rate_any_0_6h)::integer AS s2_main_raw_vaso_mismatch_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.vaso_raw_infusion_any IS DISTINCT FROM e.raw_vaso_infusion_any_0_6h)::integer AS s2_main_infusion_vaso_mismatch_n,
           COUNT(*) FILTER (WHERE a.stay_id IS NOT NULL AND a.niv_documented_evidence_any IS DISTINCT FROM
                             GREATEST(e.niv_any_0_6h,e.raw_niv_core_any_0_6h,e.upstream_niv_core_any_0_6h))::integer AS s2_main_niv_evidence_mismatch_n
    FROM tmp_mimic_e_final e
    LEFT JOIN tmp_mimic_e_s2_patient a ON a.stay_id=e.stay_id AND a.subject_id=e.subject_id AND a.hadm_id=e.hadm_id
), group_counts AS (
    SELECT COUNT(*)::integer AS s2_index_n,
           COUNT(DISTINCT stay_id)::integer AS s2_index_unique_stay_n,
           COUNT(*) FILTER (WHERE has_art_bg=1)::integer AS s2_with_art_bg_n,
           COUNT(*) FILTER (WHERE has_art_bg=0)::integer AS s2_without_art_bg_n,
           COUNT(*) FILTER (WHERE has_paired_art_bg=1)::integer AS s2_with_paired_bg_n,
           COUNT(*) FILTER (WHERE has_paired_art_bg=0)::integer AS s2_without_paired_bg_n,
           COUNT(*) FILTER (WHERE has_exact_paired_art_bg=1)::integer AS s2_with_exact_paired_bg_n,
           COUNT(*) FILTER (WHERE has_art_bg IS DISTINCT FROM has_paired_art_bg)::integer AS s2_art_vs_paired_group_mismatch_n,
           COUNT(*) FILTER (WHERE has_paired_art_bg IS DISTINCT FROM has_exact_paired_art_bg)::integer AS s2_paired_normalization_mismatch_n,
           (COUNT(*)-COUNT(*) FILTER (WHERE has_art_bg=1)-COUNT(*) FILTER (WHERE has_art_bg=0))::integer AS s2_group_balance_qc,
           COUNT(*) FILTER (WHERE niv_documented_evidence_any IS NULL OR vaso_documented_evidence_any IS NULL OR imv_status IS NULL)::integer AS s2_evidence_missing_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND niv_derived_any=1)::integer AS s2_with_bg_niv_legacy_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND niv_raw_core_any=1)::integer AS s2_with_bg_niv_raw_core_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND niv_raw_device_any=1)::integer AS s2_with_bg_niv_raw_device_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND niv_raw_mode_any=1)::integer AS s2_with_bg_niv_raw_mode_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND niv_upstream_core_any=1)::integer AS s2_with_bg_niv_upstream_core_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND niv_documented_evidence_any=1)::integer AS s2_with_bg_niv_documented_evidence_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND niv_raw_core_any=1 AND niv_derived_any=0)::integer AS s2_with_bg_niv_raw_only_vs_derived_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND niv_derived_any=1 AND niv_raw_core_any=0)::integer AS s2_with_bg_niv_derived_only_vs_raw_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND niv_raw_core_any=1 AND niv_upstream_core_any=1)::integer AS s2_with_bg_niv_raw_upstream_both_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND niv_raw_core_any=1 AND niv_upstream_core_any=0)::integer AS s2_with_bg_niv_raw_without_upstream_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND imv_status=1)::integer AS s2_with_bg_imv_status_6h_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND imv_any=1)::integer AS s2_with_bg_imv_any_0_6h_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND vaso_derived_any=1)::integer AS s2_with_bg_vaso_legacy_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND vaso_raw_positive_any=1)::integer AS s2_with_bg_vaso_raw_positive_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND vaso_raw_infusion_any=1)::integer AS s2_with_bg_vaso_raw_infusion_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND vaso_documented_evidence_any=1)::integer AS s2_with_bg_vaso_documented_evidence_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND vaso_raw_positive_any=1 AND vaso_derived_any=0)::integer AS s2_with_bg_vaso_raw_only_vs_derived_n,
           COUNT(*) FILTER (WHERE has_art_bg=1 AND vaso_derived_any=1 AND vaso_raw_positive_any=0)::integer AS s2_with_bg_vaso_derived_only_vs_raw_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND niv_derived_any=1)::integer AS s2_without_bg_niv_legacy_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND niv_raw_core_any=1)::integer AS s2_without_bg_niv_raw_core_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND niv_raw_device_any=1)::integer AS s2_without_bg_niv_raw_device_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND niv_raw_mode_any=1)::integer AS s2_without_bg_niv_raw_mode_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND niv_upstream_core_any=1)::integer AS s2_without_bg_niv_upstream_core_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND niv_documented_evidence_any=1)::integer AS s2_without_bg_niv_documented_evidence_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND niv_raw_core_any=1 AND niv_derived_any=0)::integer AS s2_without_bg_niv_raw_only_vs_derived_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND niv_derived_any=1 AND niv_raw_core_any=0)::integer AS s2_without_bg_niv_derived_only_vs_raw_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND niv_raw_core_any=1 AND niv_upstream_core_any=1)::integer AS s2_without_bg_niv_raw_upstream_both_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND niv_raw_core_any=1 AND niv_upstream_core_any=0)::integer AS s2_without_bg_niv_raw_without_upstream_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND imv_status=1)::integer AS s2_without_bg_imv_status_6h_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND imv_any=1)::integer AS s2_without_bg_imv_any_0_6h_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND vaso_derived_any=1)::integer AS s2_without_bg_vaso_legacy_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND vaso_raw_positive_any=1)::integer AS s2_without_bg_vaso_raw_positive_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND vaso_raw_infusion_any=1)::integer AS s2_without_bg_vaso_raw_infusion_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND vaso_documented_evidence_any=1)::integer AS s2_without_bg_vaso_documented_evidence_any_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND vaso_raw_positive_any=1 AND vaso_derived_any=0)::integer AS s2_without_bg_vaso_raw_only_vs_derived_n,
           COUNT(*) FILTER (WHERE has_art_bg=0 AND vaso_derived_any=1 AND vaso_raw_positive_any=0)::integer AS s2_without_bg_vaso_derived_only_vs_raw_n
    FROM tmp_mimic_e_s2_patient
)
SELECT g.*,m.* FROM group_counts g CROSS JOIN main_match m;


-- ============================================================================
-- FINAL: one patient-level result set, 1009 expected rows. E base fields are
-- unchanged; original E1 and E2 fields follow (shared ID, ICU time and cohort
-- count are included once and checked). Canonical NIV evidence is the UNION of
-- raw core, exact upstream core and derived NIV intervals; it is not a clinical
-- treatment rate. For MIMIC pressors the source-audited original derived
-- definition remains the primary documented evidence; raw positive/infusion
-- flags are kept separately. Primary model IMV and GCS are not changed.
-- All S2 fields repeat one aggregate row; read once, NEVER sum down rows.
-- ============================================================================
CREATE TEMP TABLE tmp_mimic_e_integrated_final ON COMMIT PRESERVE ROWS AS
SELECT e.*,
    n.raw_core_any_0_6h,
    n.raw_device_any_0_6h,
    n.raw_mode_any_0_6h,
    n.upstream_exact_any_0_6h,
    n.upstream_normalized_any_0_6h,
    n.normalized_only_patient_0_6h,
    n.raw_no_exact_upstream_time_n_0_6h,
    n.raw_no_normalized_upstream_time_n_0_6h,
    n.raw_device_time_n_0_6h,
    n.raw_device_no_flow_record_time_n_0_6h,
    n.dev_flow_records_all_value_null_n_0_6h,
    n.raw_device_eligible_flow_time_n_0_6h,
    n.dev_eligible_flow_other_stay_only_n_0_6h,
    n.raw_device_223834_time_n_0_6h,
    n.raw_device_227582_time_n_0_6h,
    n.raw_device_227287_time_n_0_6h,
    n.dev_eligible_flow_no_numeric_n_0_6h,
    n.raw_mode_time_n_0_6h,
    n.raw_mode_no_exact_time_n_0_6h,
    n.raw_mode_no_normalized_time_n_0_6h,
    n.od_format_only_time_n_0_6h,
    n.vs_format_only_time_n_0_6h,
    n.raw_labels_0_6h,
    n.od_format_only_labels_0_6h,
    n.vs_format_only_labels_0_6h,
    n.od_unmatched_device_labels_0_6h,
    n.reason_01_exact_device_retained_n_0_6h,
    n.reason_02_normalized_only_device_retained_n_0_6h,
    n.reason_03_od_other_stay_or_null_stay_n_0_6h,
    n.reason_04_no_eligible_flow_and_no_od_n_0_6h,
    n.reason_05_eligible_flow_but_no_od_n_0_6h,
    n.reason_06_od_present_no_match_no_eligible_flow_n_0_6h,
    n.reason_07_od_present_no_match_niv_outside_top4_n_0_6h,
    n.reason_08_od_no_match_flow_and_top4_n_0_6h,
    n.derived_niv_any_0_6h,
    n.device_reason_balance_0_6h,
    n.raw_core_any_0_12h,
    n.raw_device_any_0_12h,
    n.raw_mode_any_0_12h,
    n.upstream_exact_any_0_12h,
    n.upstream_normalized_any_0_12h,
    n.normalized_only_patient_0_12h,
    n.raw_no_exact_upstream_time_n_0_12h,
    n.raw_no_normalized_upstream_time_n_0_12h,
    n.derived_niv_any_0_12h,
    n.raw_core_any_0_24h,
    n.raw_device_any_0_24h,
    n.raw_mode_any_0_24h,
    n.upstream_exact_any_0_24h,
    n.upstream_normalized_any_0_24h,
    n.normalized_only_patient_0_24h,
    n.raw_no_exact_upstream_time_n_0_24h,
    n.raw_no_normalized_upstream_time_n_0_24h,
    n.raw_device_time_n_0_24h,
    n.raw_device_no_flow_record_time_n_0_24h,
    n.dev_flow_records_all_value_null_n_0_24h,
    n.raw_device_eligible_flow_time_n_0_24h,
    n.dev_eligible_flow_other_stay_only_n_0_24h,
    n.raw_device_223834_time_n_0_24h,
    n.raw_device_227582_time_n_0_24h,
    n.raw_device_227287_time_n_0_24h,
    n.dev_eligible_flow_no_numeric_n_0_24h,
    n.raw_mode_time_n_0_24h,
    n.raw_mode_no_exact_time_n_0_24h,
    n.raw_mode_no_normalized_time_n_0_24h,
    n.od_format_only_time_n_0_24h,
    n.vs_format_only_time_n_0_24h,
    n.raw_labels_0_24h,
    n.od_format_only_labels_0_24h,
    n.vs_format_only_labels_0_24h,
    n.od_unmatched_device_labels_0_24h,
    n.reason_01_exact_device_retained_n_0_24h,
    n.reason_02_normalized_only_device_retained_n_0_24h,
    n.reason_03_od_other_stay_or_null_stay_n_0_24h,
    n.reason_04_no_eligible_flow_and_no_od_n_0_24h,
    n.reason_05_eligible_flow_but_no_od_n_0_24h,
    n.reason_06_od_present_no_match_no_eligible_flow_n_0_24h,
    n.reason_07_od_present_no_match_niv_outside_top4_n_0_24h,
    n.reason_08_od_no_match_flow_and_top4_n_0_24h,
    n.derived_niv_any_0_24h,
    n.device_reason_balance_0_24h,
    i.cutoff_12h,
    i.original_imv_status_12h,
    i.original_imv_starttime_12h,
    i.original_imv_endtime_12h,
    i.imv_covering_interval_n_12h,
    i.trach_covering_interval_n_12h,
    i.imv_ending_exactly_at_cutoff_n_12h,
    i.interval_imv_points_by_cutoff_12h,
    i.interval_first_imv_point_12h,
    i.interval_last_imv_point_12h,
    i.interval_zero_or_one_point_qc_12h,
    i.upstream_classified_time_n_12h,
    i.upstream_imv_time_n_12h,
    i.upstream_ambiguous_time_n_12h,
    i.last_upstream_state_12h,
    i.last_upstream_time_12h,
    i.last_upstream_age_h_12h,
    i.raw_ett_time_n_12h,
    i.raw_invasive_mode_time_n_12h,
    i.raw_trach_time_n_12h,
    i.raw_imv_evidence_time_n_12h,
    i.raw_imv_evidence_last_time_12h,
    i.raw_imv_evidence_prev2h_n_12h,
    i.raw_imv_evidence_prev6h_n_12h,
    i.raw_imv_evidence_stored_by_cutoff_n_12h,
    i.raw_imv_evidence_storetime_missing_n_12h,
    i.raw_imv_evidence_no_upstream_imv_n_12h,
    i.raw_imv_evidence_outside_derived_imv_n_12h,
    i.recent_state_imv_proxy_2h_12h,
    i.recent_state_imv_proxy_6h_12h,
    i.proxy_disagreement_2h_12h,
    i.proxy_disagreement_6h_12h,
    i.cutoff_24h,
    i.original_imv_status_24h,
    i.original_imv_starttime_24h,
    i.original_imv_endtime_24h,
    i.imv_covering_interval_n_24h,
    i.trach_covering_interval_n_24h,
    i.imv_ending_exactly_at_cutoff_n_24h,
    i.interval_imv_points_by_cutoff_24h,
    i.interval_first_imv_point_24h,
    i.interval_last_imv_point_24h,
    i.interval_zero_or_one_point_qc_24h,
    i.upstream_classified_time_n_24h,
    i.upstream_imv_time_n_24h,
    i.upstream_ambiguous_time_n_24h,
    i.last_upstream_state_24h,
    i.last_upstream_time_24h,
    i.last_upstream_age_h_24h,
    i.raw_ett_time_n_24h,
    i.raw_invasive_mode_time_n_24h,
    i.raw_trach_time_n_24h,
    i.raw_imv_evidence_time_n_24h,
    i.raw_imv_evidence_last_time_24h,
    i.raw_imv_evidence_prev2h_n_24h,
    i.raw_imv_evidence_prev6h_n_24h,
    i.raw_imv_evidence_stored_by_cutoff_n_24h,
    i.raw_imv_evidence_storetime_missing_n_24h,
    i.raw_imv_evidence_no_upstream_imv_n_24h,
    i.raw_imv_evidence_outside_derived_imv_n_24h,
    i.recent_state_imv_proxy_2h_24h,
    i.recent_state_imv_proxy_6h_24h,
    i.proxy_disagreement_2h_24h,
    i.proxy_disagreement_6h_24h,
    GREATEST(e.niv_any_0_6h,e.raw_niv_core_any_0_6h,e.upstream_niv_core_any_0_6h) AS niv_documented_evidence_any_0_6h,
    e.vasopressor_any_0_6h AS vaso_documented_evidence_any_0_6h,
    GREATEST(e.niv_any_0_12h,e.raw_niv_core_any_0_12h,e.upstream_niv_core_any_0_12h) AS niv_documented_evidence_any_0_12h,
    e.vasopressor_any_0_12h AS vaso_documented_evidence_any_0_12h,
    GREATEST(e.niv_any_0_24h,e.raw_niv_core_any_0_24h,e.upstream_niv_core_any_0_24h) AS niv_documented_evidence_any_0_24h,
    e.vasopressor_any_0_24h AS vaso_documented_evidence_any_0_24h,
    (n.stay_id IS NULL)::integer AS integrated_nivqc_missing_flag,
    (i.stay_id IS NULL)::integer AS integrated_imvqc_missing_flag,
    (e.icu_intime IS DISTINCT FROM i.icu_intime)::integer AS integrated_icu_intime_mismatch_flag,
    (e.cohort_n_qc IS DISTINCT FROM i.cohort_n_qc)::integer AS integrated_cohort_n_mismatch_flag,
    (e.niv_any_0_6h IS DISTINCT FROM n.derived_niv_any_0_6h)::integer AS integrated_derived_niv_mismatch_6h,
    (e.raw_niv_core_any_0_6h IS DISTINCT FROM n.raw_core_any_0_6h)::integer AS integrated_raw_niv_mismatch_6h,
    (e.upstream_niv_core_any_0_6h IS DISTINCT FROM n.upstream_exact_any_0_6h)::integer AS integrated_upstream_niv_mismatch_6h,
    (e.niv_any_0_12h IS DISTINCT FROM n.derived_niv_any_0_12h)::integer AS integrated_derived_niv_mismatch_12h,
    (e.raw_niv_core_any_0_12h IS DISTINCT FROM n.raw_core_any_0_12h)::integer AS integrated_raw_niv_mismatch_12h,
    (e.upstream_niv_core_any_0_12h IS DISTINCT FROM n.upstream_exact_any_0_12h)::integer AS integrated_upstream_niv_mismatch_12h,
    (e.niv_any_0_24h IS DISTINCT FROM n.derived_niv_any_0_24h)::integer AS integrated_derived_niv_mismatch_24h,
    (e.raw_niv_core_any_0_24h IS DISTINCT FROM n.raw_core_any_0_24h)::integer AS integrated_raw_niv_mismatch_24h,
    (e.upstream_niv_core_any_0_24h IS DISTINCT FROM n.upstream_exact_any_0_24h)::integer AS integrated_upstream_niv_mismatch_24h,
    (e.imv_status_12h IS DISTINCT FROM i.original_imv_status_12h)::integer AS integrated_imv_mismatch_12h,
    (e.imv_status_24h IS DISTINCT FROM i.original_imv_status_24h)::integer AS integrated_imv_mismatch_24h,
    s2.s2_main_n,
    s2.s2_main_missing_n,
    s2.s2_main_no_art_n,
    s2.s2_main_no_exact_pair_n,
    s2.s2_main_derived_niv_mismatch_n,
    s2.s2_main_raw_niv_mismatch_n,
    s2.s2_main_upstream_niv_mismatch_n,
    s2.s2_main_imv_status_mismatch_n,
    s2.s2_main_imv_any_mismatch_n,
    s2.s2_main_derived_vaso_mismatch_n,
    s2.s2_main_raw_vaso_mismatch_n,
    s2.s2_main_infusion_vaso_mismatch_n,
    s2.s2_main_niv_evidence_mismatch_n,
    s2.s2_index_n,
    s2.s2_index_unique_stay_n,
    s2.s2_with_art_bg_n,
    s2.s2_without_art_bg_n,
    s2.s2_with_paired_bg_n,
    s2.s2_without_paired_bg_n,
    s2.s2_with_exact_paired_bg_n,
    s2.s2_art_vs_paired_group_mismatch_n,
    s2.s2_paired_normalization_mismatch_n,
    s2.s2_group_balance_qc,
    s2.s2_evidence_missing_n,
    s2.s2_with_bg_niv_legacy_any_n,
    s2.s2_with_bg_niv_raw_core_any_n,
    s2.s2_with_bg_niv_raw_device_any_n,
    s2.s2_with_bg_niv_raw_mode_any_n,
    s2.s2_with_bg_niv_upstream_core_any_n,
    s2.s2_with_bg_niv_documented_evidence_any_n,
    s2.s2_with_bg_niv_raw_only_vs_derived_n,
    s2.s2_with_bg_niv_derived_only_vs_raw_n,
    s2.s2_with_bg_niv_raw_upstream_both_n,
    s2.s2_with_bg_niv_raw_without_upstream_n,
    s2.s2_with_bg_imv_status_6h_n,
    s2.s2_with_bg_imv_any_0_6h_n,
    s2.s2_with_bg_vaso_legacy_any_n,
    s2.s2_with_bg_vaso_raw_positive_any_n,
    s2.s2_with_bg_vaso_raw_infusion_any_n,
    s2.s2_with_bg_vaso_documented_evidence_any_n,
    s2.s2_with_bg_vaso_raw_only_vs_derived_n,
    s2.s2_with_bg_vaso_derived_only_vs_raw_n,
    s2.s2_without_bg_niv_legacy_any_n,
    s2.s2_without_bg_niv_raw_core_any_n,
    s2.s2_without_bg_niv_raw_device_any_n,
    s2.s2_without_bg_niv_raw_mode_any_n,
    s2.s2_without_bg_niv_upstream_core_any_n,
    s2.s2_without_bg_niv_documented_evidence_any_n,
    s2.s2_without_bg_niv_raw_only_vs_derived_n,
    s2.s2_without_bg_niv_derived_only_vs_raw_n,
    s2.s2_without_bg_niv_raw_upstream_both_n,
    s2.s2_without_bg_niv_raw_without_upstream_n,
    s2.s2_without_bg_imv_status_6h_n,
    s2.s2_without_bg_imv_any_0_6h_n,
    s2.s2_without_bg_vaso_legacy_any_n,
    s2.s2_without_bg_vaso_raw_positive_any_n,
    s2.s2_without_bg_vaso_raw_infusion_any_n,
    s2.s2_without_bg_vaso_documented_evidence_any_n,
    s2.s2_without_bg_vaso_raw_only_vs_derived_n,
    s2.s2_without_bg_vaso_derived_only_vs_raw_n
FROM tmp_mimic_e_final e
LEFT JOIN tmp_nivqc_final n ON n.stay_id=e.stay_id AND n.subject_id=e.subject_id AND n.hadm_id=e.hadm_id
LEFT JOIN tmp_imvqc_final i ON i.stay_id=e.stay_id AND i.subject_id=e.subject_id AND i.hadm_id=e.hadm_id
CROSS JOIN tmp_mimic_e_s2_summary s2;
CREATE UNIQUE INDEX tmp_mimic_e_integrated_final_idx ON tmp_mimic_e_integrated_final(stay_id);

-- Only this SELECT returns rows to the Decision Chain export.
SELECT * FROM tmp_mimic_e_integrated_final ORDER BY subject_id, stay_id;
