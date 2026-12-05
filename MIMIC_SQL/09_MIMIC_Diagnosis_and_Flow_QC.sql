-- ============================================================================
-- 09 | MIMIC-IV: Hospital diagnosis composition and cohort-flow QC
-- Database: MIMIC-IV v3.1 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: revision module MIMIC-C_Diagnosis_and_Flow_QC.sql. The original
-- executable SQL, diagnosis definitions, flow audit and output schema are
-- retained. Execute the entire file in ONE PostgreSQL session, stopping on
-- error. All required temporary tables are created here; cleanup is scoped to
-- pg_temp. No persistent table is changed. No previous module is required.
--
-- Required source relations:
--   mimiciv_hosp.diagnoses_icd, mimiciv_hosp.admissions,
--   mimiciv_hosp.d_icd_diagnoses, mimiciv_icu.icustays;
--   mimiciv_derived.icustay_detail, mimiciv_derived.age, mimiciv_derived.bg.
-- The derived concepts must already exist. The historical generation version
-- of the derived tables is not pinned in the supplied script.
--
-- Purpose: Figure 1 (cohort flow), Supplementary Table S8 (diagnostic case
-- mix), and Supplementary Table S12 (diagnosis-based subgroup analyses).
-- Steps 1-5 retain the original common 24-hour landmark cohort construction.
-- Subsequent diagnosis and flow fields are descriptive or for QC only; they
-- neither restrict cohort eligibility nor enter the primary prediction models.
--
-- Diagnosis ascertainment:
--   Hospital diagnoses_icd contains billing diagnoses coded at discharge,
--   not time-stamped ICU admission diagnoses. seq_num = 1 is the first-listed
--   hospital diagnosis, not necessarily the reason for ICU admission. These
--   fields do not establish diagnosis availability at either information cutoff
--   or the cause of hypercapnic acidosis. The diagnosis subgroups are
--   retrospective and exploratory, not prospective eligibility rules.
--   Use a unique valid seq_num = 1 row for first-listed flags; absent or
--   ambiguous first-listed diagnoses remain NULL. A valid code here means a
--   nonblank code with ICD version 9 or 10, not dictionary validation.
--   Absence of a recorded code is not evidence of absence of the condition.
--
-- Code definitions (undotted codes as stored in MIMIC-IV):
--   COPD eligibility: the same exact ICD-9/10 code lists as module 01.
--   Explicit AECOPD: 49121 / J441.
--   Acute COPD with infection: 49122 / J440; these additional codes are
--   included in the expanded acute COPD-related flag, not the explicit
--   AECOPD flag. Expanded flags are retained for descriptive/QC purposes.
--   Acute respiratory failure (ARF): 51881, 51884 / J9600-J9602, J9620-J9622.
--   Acute-on-chronic respiratory failure is included in ARF and also flagged
--   separately (51884 / J9620-J9622). Chronic-only, unspecified and
--   postprocedural respiratory failure codes are not included in this ARF flag.
--   The main diagnosis subgroup uses explicit AECOPD OR ARF, not the expanded
--   acute COPD-related flag. Any-position flags can overlap; the combined
--   flag counts their union rather than adding the separate counts.
-- References retained from the source script:
-- https://mimic.mit.edu/docs/iv/modules/hosp/diagnoses_icd.html
-- https://www.thoracic.org/professionals/clinical-resources/resources-for-practices/ats-coding-billing-issues/resources/cc-icd10-webinar.pdf
--
-- Cohort-flow QC: reconstruct upstream denominators without changing the
-- landmark cohort. The early window is [-12, +6] hours, inclusive. Preserve
-- separate counts for any strict ART. record and a complete pH/PaCO2 pair.
-- Raw death, hospital-discharge and ICU-discharge conditions can overlap.
-- Report mutually exclusive reasons in this priority: death, hospital exit,
-- ICU exit (each at or before +24 hours). This is a reporting convention,
-- not a change to the original inclusion or exclusion conditions. Missing
-- admission records are counted separately. No excluded-stay identifiers
-- are exported by this module.
--
-- Output: 59 columns, one row per landmark stay. Export ALL rows of the final
-- SELECT to MIMIC-C.xlsx for the current R0 input contract, preserving names,
-- order, ICD codes as text and NULL flags. CSV requires an appropriate import
-- or conversion step before using the current R0. R0 checks the cohort IDs,
-- separates cohort-wide flow QC and prefixes new patient-level fields with c__.
-- Each of the 26 flow_* columns is repeated unchanged across all output rows;
-- use one row or a distinct value, NEVER sum these columns over patients.
-- R1 summarizes diagnoses and cohort flow; R7 uses the c__ diagnosis flags for
-- exploratory subgroup evaluations of the original fixed predictions.
--
-- Study-snapshot QC targets (not additional eligibility criteria):
--   Adult COPD-related ICU stays: 13,491; index stays: 9,111.
--   Any early ART. record: 3,835; complete early arterial pair: 3,835.
--   No complete early pair: 5,276; nearest pair not acidotic: 2,707.
--   Hypercapnic acidosis: 1,128; missing admissions: 0.
--   Raw death/hospital exit/ICU exit: 52/54/115; overlapping failures: 54.
--   Exclusive death/hospital exit/ICU exit: 52/2/65; total excluded: 119.
--   Final cohort: 1,009 unique stays; 28-day post-landmark deaths: 201.
--   All three flow balance fields must be zero. Verify exact identifier
--   agreement with module 01 and other landmark-cohort extracts after export.
--   Unique valid first-listed hospital diagnosis: 1,009.
--   Any-position explicit AECOPD: 243; ARF: 527; combined: 580 (57.5%).
--   First-listed explicit AECOPD: 39; ARF: 78; combined: 117 (11.6%).
-- These reference counts come from the archived R0/R1 outputs. Investigate
-- discrepancies rather than editing data or cohort rules to force agreement.
--
-- Data governance: the result contains credentialed patient-level records,
-- diagnosis code lists and identifiers. Keep all exports and intermediate
-- data local. Publish code, not patient-level output.
-- ============================================================================

-- Optional session settings (same as module 01)
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';

-- STEP 0. Remove only temporary tables used by this standalone task.
DROP TABLE IF EXISTS pg_temp.tmp_mimicc_result;
DROP TABLE IF EXISTS pg_temp.tmp_mimicc_flow;
DROP TABLE IF EXISTS pg_temp.tmp_mimicc_dx;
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
-- STEP 6. Aggregate ICD diagnoses for the ORIGINAL landmark stays.
-- One row per stay; no DISTINCT ON(subject_id) or arbitrary selection.
-- A unique, valid seq_num=1 row is required for first-listed flags.
-- If absent or ambiguous, first-listed code/flags remain NULL and
-- the number of such rows and their original codes are retained.
-- =========================================================
CREATE TEMP TABLE tmp_mimicc_dx
ON COMMIT PRESERVE ROWS AS
WITH diagnosis_rows AS (
    SELECT
        c.stay_id,
        d.seq_num,
        d.icd_version,
        d.icd_code,
        (d.icd_code IS NOT NULL AND BTRIM(d.icd_code) <> ''
            AND COALESCE(d.icd_version IN (9, 10), FALSE)) AS valid_code,
        COALESCE(
            (d.icd_version = 9 AND d.icd_code IN
                ('49120', '49121', '49122', '4918', '4919', '4928', '496'))
            OR
            (d.icd_version = 10 AND d.icd_code IN
                ('J440', 'J441', 'J448', 'J449', 'J430', 'J431', 'J432', 'J438', 'J439')),
            FALSE
        ) AS is_copd,
        COALESCE(
            (d.icd_version = 9 AND d.icd_code = '49121')
            OR (d.icd_version = 10 AND d.icd_code = 'J441'),
            FALSE
        ) AS is_explicit_aecopd,
        COALESCE(
            (d.icd_version = 9 AND d.icd_code = '49122')
            OR (d.icd_version = 10 AND d.icd_code = 'J440'),
            FALSE
        ) AS is_acute_copd_infection,
        COALESCE(
            (d.icd_version = 9 AND d.icd_code IN ('51881', '51884'))
            OR (d.icd_version = 10 AND d.icd_code IN
                ('J9600', 'J9601', 'J9602', 'J9620', 'J9621', 'J9622')),
            FALSE
        ) AS is_arf,
        COALESCE(
            (d.icd_version = 9 AND d.icd_code = '51884')
            OR (d.icd_version = 10 AND d.icd_code IN ('J9620', 'J9621', 'J9622')),
            FALSE
        ) AS is_acute_on_chronic_rf
    FROM tmp_l24_cohort AS c
    INNER JOIN mimiciv_hosp.diagnoses_icd AS d
        ON d.subject_id = c.subject_id
       AND d.hadm_id = c.hadm_id
), labeled AS (
    SELECT r.*,
        (r.is_explicit_aecopd OR r.is_acute_copd_infection) AS is_acute_copd_related,
        (r.is_explicit_aecopd OR r.is_arf) AS is_explicit_aecopd_or_arf,
        CONCAT('ICD', r.icd_version, ':', r.icd_code) AS code_label
    FROM diagnosis_rows AS r
), aggregated AS (
    SELECT
        stay_id,
        COUNT(*) AS diagnosis_n_rows,
        COUNT(*) FILTER (WHERE valid_code) AS diagnosis_n_valid_codes,
        COUNT(*) FILTER (WHERE seq_num = 1) AS seq1_n_rows,
        COUNT(*) FILTER (WHERE seq_num = 1 AND valid_code) AS seq1_n_valid_codes,
        MAX(icd_version) FILTER (WHERE seq_num = 1 AND valid_code) AS seq1_icd_version_raw,
        MAX(icd_code) FILTER (WHERE seq_num = 1 AND valid_code) AS seq1_icd_code_raw,
        STRING_AGG(code_label, '; ' ORDER BY icd_version, icd_code)
            FILTER (WHERE seq_num = 1) AS seq1_code_list,
        STRING_AGG(DISTINCT code_label, '; ' ORDER BY code_label)
            FILTER (WHERE is_copd) AS copd_code_list,
        STRING_AGG(DISTINCT code_label, '; ' ORDER BY code_label)
            FILTER (WHERE is_acute_copd_related) AS acute_copd_related_code_list,
        STRING_AGG(DISTINCT code_label, '; ' ORDER BY code_label)
            FILTER (WHERE is_arf) AS arf_code_list,
        BOOL_OR(is_copd) AS copd_any,
        BOOL_OR(is_explicit_aecopd) AS aecopd_explicit_any,
        BOOL_OR(is_acute_copd_infection) AS acute_copd_infection_any,
        BOOL_OR(is_acute_copd_related) AS acute_copd_related_any,
        BOOL_OR(is_arf) AS arf_any,
        BOOL_OR(is_acute_on_chronic_rf) AS acute_on_chronic_rf_any,
        BOOL_OR(is_explicit_aecopd_or_arf) AS explicit_aecopd_or_arf_any,
        BOOL_OR(is_copd) FILTER (WHERE seq_num = 1 AND valid_code) AS copd_seq1,
        BOOL_OR(is_explicit_aecopd) FILTER (WHERE seq_num = 1 AND valid_code) AS aecopd_explicit_seq1,
        BOOL_OR(is_acute_copd_infection) FILTER (WHERE seq_num = 1 AND valid_code) AS acute_copd_infection_seq1,
        BOOL_OR(is_acute_copd_related) FILTER (WHERE seq_num = 1 AND valid_code) AS acute_copd_related_seq1,
        BOOL_OR(is_arf) FILTER (WHERE seq_num = 1 AND valid_code) AS arf_seq1,
        BOOL_OR(is_acute_on_chronic_rf) FILTER (WHERE seq_num = 1 AND valid_code) AS acute_on_chronic_rf_seq1,
        BOOL_OR(is_explicit_aecopd_or_arf) FILTER (WHERE seq_num = 1 AND valid_code) AS explicit_aecopd_or_arf_seq1
    FROM labeled
    GROUP BY stay_id
)
SELECT
    c.stay_id,
    COALESCE(g.diagnosis_n_rows, 0) AS diagnosis_n_rows,
    COALESCE(g.diagnosis_n_valid_codes, 0) AS diagnosis_n_valid_codes,
    COALESCE(g.seq1_n_rows, 0) AS seq1_n_rows,
    COALESCE(g.seq1_n_valid_codes, 0) AS seq1_n_valid_codes,
    COALESCE(g.seq1_n_rows = 1 AND g.seq1_n_valid_codes = 1, FALSE)::integer AS seq1_unique_valid_flag,
    CASE WHEN g.seq1_n_rows = 1 AND g.seq1_n_valid_codes = 1
        THEN g.seq1_icd_version_raw END AS seq1_icd_version,
    CASE WHEN g.seq1_n_rows = 1 AND g.seq1_n_valid_codes = 1
        THEN g.seq1_icd_code_raw END AS seq1_icd_code,
    g.seq1_code_list,
    g.copd_code_list,
    g.acute_copd_related_code_list,
    g.arf_code_list,
    CASE WHEN g.diagnosis_n_valid_codes > 0 THEN g.copd_any::integer END AS copd_any_flag,
    CASE WHEN g.diagnosis_n_valid_codes > 0 THEN g.aecopd_explicit_any::integer END AS aecopd_explicit_any_flag,
    CASE WHEN g.diagnosis_n_valid_codes > 0 THEN g.acute_copd_infection_any::integer END AS acute_copd_infection_any_flag,
    CASE WHEN g.diagnosis_n_valid_codes > 0 THEN g.acute_copd_related_any::integer END AS acute_copd_related_any_flag,
    CASE WHEN g.diagnosis_n_valid_codes > 0 THEN g.arf_any::integer END AS arf_any_flag,
    CASE WHEN g.diagnosis_n_valid_codes > 0 THEN g.acute_on_chronic_rf_any::integer END AS acute_on_chronic_rf_any_flag,
    CASE WHEN g.diagnosis_n_valid_codes > 0 THEN g.explicit_aecopd_or_arf_any::integer END AS explicit_aecopd_or_arf_any_flag,
    CASE WHEN g.seq1_n_rows = 1 AND g.seq1_n_valid_codes = 1 THEN g.copd_seq1::integer END AS copd_seq1_flag,
    CASE WHEN g.seq1_n_rows = 1 AND g.seq1_n_valid_codes = 1 THEN g.aecopd_explicit_seq1::integer END AS aecopd_explicit_seq1_flag,
    CASE WHEN g.seq1_n_rows = 1 AND g.seq1_n_valid_codes = 1 THEN g.acute_copd_infection_seq1::integer END AS acute_copd_infection_seq1_flag,
    CASE WHEN g.seq1_n_rows = 1 AND g.seq1_n_valid_codes = 1 THEN g.acute_copd_related_seq1::integer END AS acute_copd_related_seq1_flag,
    CASE WHEN g.seq1_n_rows = 1 AND g.seq1_n_valid_codes = 1 THEN g.arf_seq1::integer END AS arf_seq1_flag,
    CASE WHEN g.seq1_n_rows = 1 AND g.seq1_n_valid_codes = 1 THEN g.acute_on_chronic_rf_seq1::integer END AS acute_on_chronic_rf_seq1_flag,
    CASE WHEN g.seq1_n_rows = 1 AND g.seq1_n_valid_codes = 1 THEN g.explicit_aecopd_or_arf_seq1::integer END AS explicit_aecopd_or_arf_seq1_flag
FROM tmp_l24_cohort AS c
LEFT JOIN aggregated AS g ON g.stay_id = c.stay_id;

CREATE UNIQUE INDEX tmp_mimicc_dx_stay_idx ON tmp_mimicc_dx (stay_id);
ANALYZE tmp_mimicc_dx;

-- =========================================================
-- STEP 7. Cohort-wide flow audit, no patient-level exclusions exported.
-- Early window [-12, +6] h inclusive, strict ART. label.
-- The original Step 4 has already removed non-acidotic pairs.
-- Reconstruct upstream denominators without changing the original cohort.
-- Same mutually exclusive landmark exclusion priority as original MIMIC-06:
-- death -> hospital discharge -> ICU discharge. This is a reporting
-- convention, NOT a change to inclusion/exclusion logic.
-- =========================================================
CREATE TEMP TABLE tmp_mimicc_flow
ON COMMIT PRESERVE ROWS AS
WITH adult_copd_icu AS (
    SELECT COUNT(DISTINCT i.stay_id) AS n
    FROM mimiciv_derived.icustay_detail AS i
    INNER JOIN tmp_l24_copd_hadm AS d ON d.hadm_id = i.hadm_id
    INNER JOIN mimiciv_derived.age AS ag ON ag.hadm_id = i.hadm_id
    INNER JOIN mimiciv_hosp.admissions AS adm ON adm.hadm_id = i.hadm_id
    WHERE ag.age BETWEEN 18 AND 120
), early_art AS (
    -- Includes ART. rows even if pH or PaCO2 is missing; unlike Step 3.
    SELECT COUNT(*) AS n
    FROM tmp_l24_basic AS b
    WHERE EXISTS (
        SELECT 1
        FROM mimiciv_derived.bg AS bg
        WHERE bg.subject_id = b.subject_id
          AND bg.hadm_id = b.hadm_id
          AND bg.charttime BETWEEN b.icu_intime - INTERVAL '12 hour'
                               AND b.icu_intime + INTERVAL '6 hour'
          AND bg.specimen = 'ART.'
    )
), complete_pair AS (
    SELECT COUNT(DISTINCT stay_id) AS n
    FROM tmp_l24_bg_events
    WHERE charttime <= icu_intime + INTERVAL '6 hour'
), acidotic_flags AS (
    SELECT b.stay_id,
        (a.hadm_id IS NULL) AS missing_admission,
        (a.deathtime IS NOT NULL AND a.deathtime <= b.icu_intime + INTERVAL '24 hour') AS died,
        (a.dischtime IS NOT NULL AND a.dischtime <= b.icu_intime + INTERVAL '24 hour') AS hosp_disch,
        (b.icu_outtime IS NOT NULL AND b.icu_outtime <= b.icu_intime + INTERVAL '24 hour') AS icu_disch
    FROM tmp_l24_eligibility_bg AS b
    LEFT JOIN mimiciv_hosp.admissions AS a ON a.hadm_id = b.hadm_id
), l24 AS (
    SELECT COUNT(*) AS n_hypercapnic,
        COUNT(*) FILTER (WHERE missing_admission) AS n_missing_admission,
        COUNT(*) FILTER (WHERE NOT missing_admission AND died) AS n_death_raw,
        COUNT(*) FILTER (WHERE NOT missing_admission AND hosp_disch) AS n_hosp_raw,
        COUNT(*) FILTER (WHERE NOT missing_admission AND icu_disch) AS n_icu_raw,
        COUNT(*) FILTER (WHERE NOT missing_admission AND (died OR hosp_disch OR icu_disch)) AS n_any_raw,
        COUNT(*) FILTER (WHERE NOT missing_admission AND
            (died::integer + hosp_disch::integer + icu_disch::integer) > 1) AS n_overlap,
        COUNT(*) FILTER (WHERE NOT missing_admission AND died) AS n_death_exclusive,
        COUNT(*) FILTER (WHERE NOT missing_admission AND NOT died AND hosp_disch) AS n_hosp_exclusive,
        COUNT(*) FILTER (WHERE NOT missing_admission AND NOT died AND NOT hosp_disch AND icu_disch) AS n_icu_exclusive,
        COUNT(*) FILTER (WHERE NOT missing_admission AND NOT died AND NOT hosp_disch AND NOT icu_disch) AS n_pass
    FROM acidotic_flags
), final_counts AS (
    SELECT COUNT(*) AS n_final,
        COUNT(DISTINCT stay_id) AS n_final_unique_stay,
        COUNT(*) FILTER (WHERE deathtime IS NOT NULL AND deathtime > landmark_time
            AND deathtime <= landmark_time + INTERVAL '28 day') AS n_28d_deaths,
        COUNT(*) FILTER (WHERE dischtime IS NULL) AS n_final_missing_hosp_dischtime,
        COUNT(*) FILTER (WHERE icu_outtime IS NULL) AS n_final_missing_icu_outtime
    FROM tmp_l24_cohort
), index_count AS (
    SELECT COUNT(*) AS n FROM tmp_l24_basic
)
SELECT
    ad.n AS flow_n_adult_copd_icu,
    ix.n AS flow_n_index,
    ad.n - ix.n AS flow_n_nonindex_stays,
    ea.n AS flow_n_any_early_art,
    ix.n - ea.n AS flow_n_no_early_art,
    cp.n AS flow_n_complete_early_art_pair,
    ea.n - cp.n AS flow_n_art_without_complete_pair,
    lc.n_hypercapnic AS flow_n_hypercapnic_acidosis,
    cp.n - lc.n_hypercapnic AS flow_n_nearest_pair_not_acidotic,
    lc.n_missing_admission AS flow_n_missing_admission,
    lc.n_death_raw AS flow_n_death_by24_raw,
    lc.n_hosp_raw AS flow_n_hosp_discharge_by24_raw,
    lc.n_icu_raw AS flow_n_icu_discharge_by24_raw,
    lc.n_any_raw AS flow_n_any_l24_failure,
    lc.n_overlap AS flow_n_overlapping_l24_failures,
    lc.n_death_exclusive AS flow_n_death_by24_exclusive,
    lc.n_hosp_exclusive AS flow_n_hosp_discharge_by24_exclusive,
    lc.n_icu_exclusive AS flow_n_icu_discharge_by24_exclusive,
    fc.n_final AS flow_n_final,
    fc.n_final_unique_stay AS flow_n_final_unique_stay,
    fc.n_28d_deaths AS flow_n_28d_deaths,
    fc.n_final_missing_hosp_dischtime AS flow_n_final_missing_hosp_dischtime,
    fc.n_final_missing_icu_outtime AS flow_n_final_missing_icu_outtime,
    -- All three balance checks should be exactly zero.
    lc.n_any_raw - lc.n_death_exclusive - lc.n_hosp_exclusive - lc.n_icu_exclusive AS flow_l24_reason_balance,
    lc.n_pass - fc.n_final AS flow_l24_pass_balance,
    lc.n_hypercapnic - lc.n_missing_admission - lc.n_death_exclusive
        - lc.n_hosp_exclusive - lc.n_icu_exclusive - fc.n_final AS flow_total_balance
FROM adult_copd_icu AS ad
CROSS JOIN index_count AS ix
CROSS JOIN early_art AS ea
CROSS JOIN complete_pair AS cp
CROSS JOIN l24 AS lc
CROSS JOIN final_counts AS fc;

-- =========================================================
-- STEP 8. Final output: one row per original landmark ICU stay.
-- Title lookup uses both code AND ICD version; the aggregate prevents a
-- dictionary duplicate from multiplying a cohort row. If conflicting
-- titles occur, retain NULL for the title and flag the number of titles.
-- The admission context fields are descriptive, not ICU admission causes.
-- =========================================================
CREATE TEMP TABLE tmp_mimicc_result
ON COMMIT PRESERVE ROWS AS
SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,
    a.admission_type,
    a.admission_location,
    i.first_careunit,
    d.diagnosis_n_rows,
    d.diagnosis_n_valid_codes,
    d.seq1_n_rows,
    d.seq1_n_valid_codes,
    d.seq1_unique_valid_flag,
    d.seq1_icd_version,
    d.seq1_icd_code,
    CASE WHEN title.n_titles = 1 THEN title.long_title END AS seq1_icd_title,
    title.n_titles AS seq1_dictionary_n_titles,
    d.seq1_code_list,
    d.copd_code_list,
    d.acute_copd_related_code_list,
    d.arf_code_list,
    d.copd_any_flag,
    d.aecopd_explicit_any_flag,
    d.acute_copd_infection_any_flag,
    d.acute_copd_related_any_flag,
    d.arf_any_flag,
    d.acute_on_chronic_rf_any_flag,
    d.explicit_aecopd_or_arf_any_flag,
    d.copd_seq1_flag,
    d.aecopd_explicit_seq1_flag,
    d.acute_copd_infection_seq1_flag,
    d.acute_copd_related_seq1_flag,
    d.arf_seq1_flag,
    d.acute_on_chronic_rf_seq1_flag,
    d.explicit_aecopd_or_arf_seq1_flag,
    f.*
FROM tmp_l24_cohort AS c
LEFT JOIN tmp_mimicc_dx AS d ON d.stay_id = c.stay_id
LEFT JOIN mimiciv_hosp.admissions AS a
    ON a.subject_id = c.subject_id AND a.hadm_id = c.hadm_id
LEFT JOIN mimiciv_icu.icustays AS i
    ON i.subject_id = c.subject_id AND i.hadm_id = c.hadm_id AND i.stay_id = c.stay_id
LEFT JOIN LATERAL (
    SELECT MIN(x.long_title) AS long_title,
           COUNT(DISTINCT x.long_title) AS n_titles
    FROM mimiciv_hosp.d_icd_diagnoses AS x
    WHERE x.icd_version = d.seq1_icd_version AND x.icd_code = d.seq1_icd_code
) AS title ON TRUE
CROSS JOIN tmp_mimicc_flow AS f;

-- Fail rather than silently return duplicate stay IDs.
CREATE UNIQUE INDEX tmp_mimicc_result_stay_idx ON tmp_mimicc_result (stay_id);

-- ONLY result set to be exported by the standalone task.
-- Expected: 1009 rows, 59 columns; every flow_* column is a repeated constant.
SELECT *
FROM tmp_mimicc_result
ORDER BY subject_id, hadm_id, stay_id;
