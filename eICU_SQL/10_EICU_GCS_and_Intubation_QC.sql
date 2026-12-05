-- ============================================================================
-- 10_EICU_GCS_and_Intubation_QC.sql
-- Public-release SQL for the COPD hypercapnic acidosis landmark study
-- Database: eICU Collaborative Research Database v2.0
-- Dialect: PostgreSQL
--
-- PURPOSE
--   Reproduce the original 12-h and 24-h GCS predictors and audit their source,
--   component documentation, entry timing, and respiratory-support context.
--   This module also evaluates an entry-restricted GCS proxy for source-timing
--   sensitivity checks. The proxy is audit-only and is NOT used as the primary
--   predictor in the study models.
--
-- COHORT
--   The common 24-h landmark cohort is reconstructed independently in this file
--   using the same direct ICD-code COPD definition and the same ABG/landmark
--   rules as the other public eICU modules.
--
-- DIRECT ICD CODES USED FOR COHORT IDENTIFICATION
--   ICD-9-CM: 491.20, 491.21
--   ICD-10-CM: J44.9, J44.1
--   Matching is performed at patientunitstayid level; no local diagnosis
--   dictionary schema is required.
--
-- ORIGINAL GCS DEFINITION
--   * Nursing-chart offset from ICU admission is the primary observation time.
--   * At each offset, a valid recorded total GCS (3-15) is preferred.
--   * If no valid total is available, a complete same-offset numeric Eye,
--     Verbal, and Motor combination is reconstructed (1-4, 1-5, 1-6).
--   * No investigator-assigned default GCS or verbal score is introduced.
--   * The latest valid observation at or before each cutoff is selected.
--
-- ENTRY-RESTRICTED SOURCE-TIMING AUDIT
--   The original predictor uses chart offset only. A separate audit re-extracts
--   GCS requiring both chart offset and known entry offset to be at or before
--   the corresponding cutoff. This is a proxy for documentation timing, not a
--   reconstruction of information known to a clinician in real time.
--
-- INTUBATION / RESPIRATORY-SUPPORT QC
--   The original respiratory-support hierarchy from EICU-02 is applied at the
--   12-h/24-h cutoffs and at the selected GCS observation time. A numeric
--   verbal score of 1 alone does not establish intubation. eICU does not provide
--   the same explicit "No Response-ETT" indicator used in the MIMIC-IV audit;
--   broader airway/intubation text is retained only as contextual QC evidence.
--
-- APACHE GCS INPUTS
--   First-day APACHE GCS components are retained only for secondary source QC.
--   They are never substituted into the study's 12-h or 24-h GCS predictors.
--
-- EXPECTED REPRODUCTION TARGETS FROM THE LOCKED ANALYSIS
--   Final landmark cohort                         2,112
--   Original GCS observed by 12 h                1,452
--   Original GCS observed by 24 h                1,542
--   Entry-restricted GCS observed by 12 h        1,426
--   Entry-restricted GCS observed by 24 h        1,536
--   Original IMV positive at 12 h                  520
--   Original IMV positive at 24 h                  453
--   Final output rows                            2,112
--   Final output columns                           215
--
--   Additional descriptive targets used in Supplementary Table S3:
--     Complete numerical GCS components among observed GCS:
--       12 h: 1,174 / 1,452 (80.9%)
--       24 h: 1,245 / 1,542 (80.7%)
--     Numerical verbal score = 1 among available verbal scores:
--       12 h: 327 / 1,174 (27.9%)
--       24 h: 303 / 1,245 (24.3%)
--
-- OUTPUT
--   One row per eligible ICU stay, ordered by uniquepid,
--   patienthealthsystemstayid, patientunitstayid. The current R0 import layer
--   expects this export as EICU-D.xlsx and validates all 215 field names.
--
-- DATA SHARING
--   This repository contains extraction/analysis code only. Patient-level eICU
--   data and exported patient-level intermediate files must not be committed.
--
-- REPRODUCIBILITY NOTE
--   Expected counts above are QC targets from the study's locked data snapshot;
--   they are not hard-coded filters. This public file preserves the executable
--   SQL used in the revision analysis. Database-level rerunning is still needed
--   to confirm reproducibility in another local eICU installation.
-- ============================================================================

-- ============================================================================
-- EICU-D: GCS documentation, intubation and cutoff/source QC
-- eICU-CRD v2.0 / PostgreSQL; one standalone SQL task, one final result set.
-- Reviewer 2: GCS missingness, intubation, sedation and predictor contribution.
--
-- A1 direct ICD cohort Steps 1-5 are copied verbatim. No local dictionary.
-- Expected final cohort: 2112 unique stays, identical three IDs to A1/B-v2/C.
--
-- ORIGINAL predictor: EICU-03 nursecharting, chart offset 0..cutoff inclusive.
-- Valid recorded total (3..15) preferred at each offset, otherwise complete
-- same-offset E/V/M (1..4,1..5,1..6). Duplicate numeric records ranked by
-- entry offset DESC NULLS LAST, nursingchartid DESC NULLS LAST. Last eligible
-- observation selected. Numeric parsing/casting, labels and bounds retained.
-- No investigator-assigned V=1 or normal GCS, no substitution from APACHE.
-- The last observed value within 0..cutoff is retained even if not newly
-- measured since 12h; no value is invented for a missing window.
--
-- The original EICU-03 scoring CTEs are reused with a variant_cutoff key:
--   0 = original chart-offset rule (NOT an hour-zero cutoff),
--   720/1440 = audit-only re-extraction restricted to non-NULL entry offset
--              <= that cutoff as well as chart offset <= that cutoff.
-- The entry-restricted proxy is not the original model and is not a proof of
-- what a clinician knew in real time; source entry time can differ from bedside
-- availability. Unknown entry offsets are excluded only in this proxy.
-- Original input selection, integer casts and duplicate ranking stay unchanged.
--
-- Broader nursing documentation is retained for QC ONLY, including the
-- MIT-LCP Best Eye/Verbal/Motor Response labels and text such as
-- 'Trached or intubated', 'Unable to score due to medication'.
-- Text markers are not assigned numeric values. They can indicate documentation
-- limitations, not confirmed medication administration or neurological status.
-- A numerical V=1 by itself does NOT establish intubation. When the total is
-- recorded, same-offset components are contextual, not necessarily used to
-- construct that recorded total. Expanded text evidence may be at different
-- offsets; do not infer it explains all missing GCS or all V=1 values.
--
-- Original EICU-02 respiratory-support classifier, ventilation intervals and
-- invasive airway evidence are reused. Apply its 4-hour priority hierarchy at
-- 12h/24h and at the selected GCS observation time (latter = contextual proxy).
-- Original no-evidence convention IMV=0 is retained, but separate evidence
-- flags are emitted. A retrospective interval may use later documentation;
-- this is NOT independent validation of prospective real-time availability.
-- Tracheostomy alone is not classified as active IMV. Airway evidence does not
-- itself prove ventilation; a missing label is not proof of absence.
--
-- APACHE APS first-day GCS inputs are secondary, untimed documentation QC only;
-- never substituted into either GCS predictor (especially not the 12h model).
-- E will audit medication infusions separately. No new outcome/eligibility rules.
--
-- References (labels/source audit; no change to original predictor):
-- https://github.com/MIT-LCP/eicu-code/blob/main/concepts/pivoted/pivoted-gcs.sql
-- https://github.com/MIT-LCP/eicu-code/blob/main/concepts/pivoted/pivoted-score.sql
-- Original study code archive: EICU-03.txt, EICU-02.txt; A1 validated ICD code.
-- ============================================================================

-- STEP 0. Drop only these temporary tables.
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_long;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_apache;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_support;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_airway;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_vent_intervals;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_resp_states;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_window;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_targets;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_gcs_offsets;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_nurse;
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



-- ============================================================================
-- STEP 6. GCS nursing documentation, preserving raw labels/values and offsets
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_d_nurse ON COMMIT PRESERVE ROWS AS
WITH raw AS (
    SELECT c.patientunitstayid,
           nc.nursingchartid,
           nc.nursingchartoffset AS offset_min,
           nc.nursingchartentryoffset AS entry_offset_min,
           LOWER(TRIM(COALESCE(nc.nursingchartcelltypecat,''))) AS category,
           LOWER(TRIM(COALESCE(nc.nursingchartcelltypevallabel,''))) AS label,
           LOWER(TRIM(COALESCE(nc.nursingchartcelltypevalname,''))) AS name,
           TRIM(COALESCE(nc.nursingchartvalue,'')) AS raw_value,
           CASE WHEN TRIM(COALESCE(nc.nursingchartvalue,'')) ~ '^[0-9]+([.][0-9]+)?$'
                THEN TRIM(nc.nursingchartvalue)::numeric END AS numeric_value
    FROM tmp_eicu_l24_cohort c
    JOIN eicu_crd.nursecharting nc
      ON nc.patientunitstayid=c.patientunitstayid
     AND nc.nursingchartoffset BETWEEN 0 AND 1440
    WHERE LOWER(TRIM(COALESCE(nc.nursingchartcelltypevallabel,''))) LIKE '%glasgow%'
       OR LOWER(TRIM(COALESCE(nc.nursingchartcelltypevalname,''))) LIKE '%glasgow%'
       OR LOWER(TRIM(COALESCE(nc.nursingchartcelltypevalname,''))) LIKE '%gcs%'
       OR LOWER(TRIM(COALESCE(nc.nursingchartcelltypevallabel,'')))
            IN ('best eye response','best verbal response','best motor response')
       OR LOWER(TRIM(COALESCE(nc.nursingchartcelltypevalname,'')))
            IN ('best eye response','best verbal response','best motor response')
), roles AS (
    SELECT r.*,
           (label LIKE '%glasgow%' OR name LIKE '%glasgow%' OR name LIKE '%gcs%')
               AS original_scope,
           CASE
             WHEN (label='glasgow coma score' AND name='gcs total')
               OR (label='score (glasgow coma scale)' AND name='value') THEN 'total'
             WHEN name IN ('eyes','eye','eye opening','gcs eye','gcs eyes','best eye response')
               OR name LIKE '%eye opening%' OR name LIKE '%gcs eye%'
               OR label LIKE '%eye opening%' OR label LIKE '%gcs eye%'
               OR label='best eye response' THEN 'eye'
             WHEN name IN ('verbal','verbal response','gcs verbal')
               OR name LIKE '%verbal%' OR label LIKE '%verbal%' THEN 'verbal'
             WHEN name IN ('motor','motor response','gcs motor')
               OR name LIKE '%motor%' OR label LIKE '%motor%' THEN 'motor'
             ELSE 'other'
           END AS role_qc
    FROM raw r
)
SELECT r.*,
       (role_qc IN ('verbal','total') AND (
          LOWER(raw_value) ~ '(intubat|trach|endotracheal|(^|[^a-z])ett([^a-z]|$))'
          OR LOWER(raw_value) ~ '^[0-9]+[ ]*t$'
       )) AS airway_text_flag,
       (role_qc <> 'other' AND LOWER(raw_value) ~ '(unable|unassess|not assess|not test|untest|cannot|can.t score|not scor|^nt$|^n/a$)')
          AS unable_text_flag,
       (role_qc <> 'other' AND LOWER(raw_value) ~ '(medication|sedat|paraly[sz]|neuromuscular)')
          AS medication_text_flag,
       (role_qc='verbal' AND numeric_value=1) AS verbal_numeric1_flag,
       (role_qc='verbal' AND raw_value<>'' AND numeric_value IS NULL) AS verbal_nonnumeric_flag
FROM roles r;
CREATE INDEX tmp_eicu_d_nurse_idx ON tmp_eicu_d_nurse(patientunitstayid,offset_min);
ANALYZE tmp_eicu_d_nurse;

-- ============================================================================
-- STEP 7. Reproduce original GCS and perform independent entry-time proxy QC
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_d_gcs_offsets ON COMMIT PRESERVE ROWS AS
WITH gcs_raw AS MATERIALIZED (
    SELECT v.variant_cutoff, r.patientunitstayid, r.offset_min,
           r.entry_offset_min, r.nursingchartid, r.label, r.name,
           r.raw_value, r.numeric_value
    FROM tmp_eicu_d_nurse r
    CROSS JOIN (VALUES (0),(720),(1440)) v(variant_cutoff)
    WHERE r.original_scope
      AND (v.variant_cutoff=0 OR (r.offset_min<=v.variant_cutoff
                              AND r.entry_offset_min<=v.variant_cutoff))
),
recorded_total_ranked AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,

        numeric_value::integer AS gcs_total,

        ROW_NUMBER() OVER (
            PARTITION BY
                variant_cutoff,
                patientunitstayid,
                offset_min

            ORDER BY
                entry_offset_min DESC NULLS LAST,
                nursingchartid DESC NULLS LAST
        ) AS rn

    FROM gcs_raw

    WHERE numeric_value BETWEEN 3 AND 15

      AND (
            (
                label = 'glasgow coma score'
                AND name = 'gcs total'
            )

            OR

            (
                label = 'score (glasgow coma scale)'
                AND name = 'value'
            )
          )
),

gcs_total_recorded AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total

    FROM recorded_total_ranked

    WHERE rn = 1
),

-- =========================================================
-- Identify numeric GCS component records
--
-- Components:
--   Eye
--   Verbal
--   Motor
-- =========================================================
gcs_component_candidates AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,

        CASE
            WHEN
                (
                       name IN (
                           'eyes',
                           'eye',
                           'eye opening',
                           'gcs eye',
                           'gcs eyes'
                       )
                    OR name LIKE '%eye opening%'
                    OR name LIKE '%gcs eye%'
                    OR label LIKE '%eye opening%'
                    OR label LIKE '%gcs eye%'
                )
                AND numeric_value BETWEEN 1 AND 4
            THEN 'eye'

            WHEN
                (
                       name IN (
                           'verbal',
                           'verbal response',
                           'gcs verbal'
                       )
                    OR name LIKE '%verbal%'
                    OR label LIKE '%verbal%'
                )
                AND numeric_value BETWEEN 1 AND 5
            THEN 'verbal'

            WHEN
                (
                       name IN (
                           'motor',
                           'motor response',
                           'gcs motor'
                       )
                    OR name LIKE '%motor%'
                    OR label LIKE '%motor%'
                )
                AND numeric_value BETWEEN 1 AND 6
            THEN 'motor'

            ELSE NULL
        END AS component_name,

        numeric_value::integer AS component_value

    FROM gcs_raw

    WHERE numeric_value IS NOT NULL
),

-- =========================================================
-- If duplicate values exist for a component at the same
-- offset, retain the latest entered record
-- =========================================================
gcs_component_ranked AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        component_name,
        component_value,

        ROW_NUMBER() OVER (
            PARTITION BY
                variant_cutoff,
                patientunitstayid,
                offset_min,
                component_name

            ORDER BY
                entry_offset_min DESC NULLS LAST,
                nursingchartid DESC NULLS LAST
        ) AS rn

    FROM gcs_component_candidates

    WHERE component_name IS NOT NULL
),

gcs_component_latest AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        component_name,
        component_value

    FROM gcs_component_ranked

    WHERE rn = 1
),

-- =========================================================
-- Pivot Eye, Verbal and Motor values at the same offset
-- =========================================================
gcs_components_at_offset AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,

        MAX(entry_offset_min)
            AS latest_component_entry_offset_min,

        MAX(nursingchartid)
            AS latest_component_chart_id,

        MAX(
            CASE
                WHEN component_name = 'eye'
                    THEN component_value
            END
        ) AS gcs_eye,

        MAX(
            CASE
                WHEN component_name = 'verbal'
                    THEN component_value
            END
        ) AS gcs_verbal,

        MAX(
            CASE
                WHEN component_name = 'motor'
                    THEN component_value
            END
        ) AS gcs_motor

    FROM gcs_component_latest

    GROUP BY
        variant_cutoff,
        patientunitstayid,
        offset_min
),

-- =========================================================
-- Reconstruct total only when all three components exist
-- at exactly the same nursing-chart offset
-- =========================================================
gcs_component_total AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,

        latest_component_entry_offset_min
            AS entry_offset_min,

        latest_component_chart_id
            AS nursingchartid,

        (
            gcs_eye
            + gcs_verbal
            + gcs_motor
        )::integer AS gcs_total

    FROM gcs_components_at_offset

    WHERE gcs_eye IS NOT NULL
      AND gcs_verbal IS NOT NULL
      AND gcs_motor IS NOT NULL

      AND (
            gcs_eye
            + gcs_verbal
            + gcs_motor
          ) BETWEEN 3 AND 15
),

-- =========================================================
-- Combine recorded and reconstructed totals
--
-- Priority at the same offset:
--   recorded total = priority 1
--   component sum  = priority 2
-- =========================================================
gcs_total_candidates AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total,
        1::integer AS source_priority

    FROM gcs_total_recorded

    UNION ALL

    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total,
        2::integer AS source_priority

    FROM gcs_component_total
),

-- =========================================================
-- At each offset, prefer recorded total over reconstructed
-- component total
-- =========================================================
gcs_at_offset AS (
    SELECT DISTINCT ON (
        variant_cutoff,
        patientunitstayid,
        offset_min
    )
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total,
        source_priority

    FROM gcs_total_candidates

    ORDER BY
        variant_cutoff,
        patientunitstayid,
        offset_min,
        source_priority ASC,
        entry_offset_min DESC NULLS LAST,
        nursingchartid DESC NULLS LAST
),
component_entries AS (
    SELECT variant_cutoff, patientunitstayid, offset_min,
           COUNT(*)::integer AS component_n,
           COUNT(entry_offset_min)::integer AS component_entry_known_n,
           MAX(entry_offset_min) FILTER (WHERE component_name='eye') AS eye_entry_offset,
           MAX(entry_offset_min) FILTER (WHERE component_name='verbal') AS verbal_entry_offset,
           MAX(entry_offset_min) FILTER (WHERE component_name='motor') AS motor_entry_offset,
           MAX(nursingchartid) FILTER (WHERE component_name='verbal') AS verbal_chart_id
    FROM gcs_component_latest
    GROUP BY variant_cutoff,patientunitstayid,offset_min
)
SELECT g.variant_cutoff,g.patientunitstayid,g.offset_min,
       g.gcs_total,g.entry_offset_min,g.nursingchartid,g.source_priority,
       CASE g.source_priority WHEN 1 THEN 'recorded_total' WHEN 2 THEN 'component_sum' END AS gcs_source,
       r.gcs_total AS recorded_total_at_offset,
       x.gcs_total AS component_sum_at_offset,
       e.gcs_eye,e.gcs_verbal,e.gcs_motor,
       d.eye_entry_offset,d.verbal_entry_offset,d.motor_entry_offset,
       COALESCE(d.component_n,0)::integer AS numeric_component_n,
       COALESCE(d.component_entry_known_n,0)::integer AS component_entry_known_n,
       v.raw_value AS selected_numeric_verbal_raw_value,
       v.label AS selected_numeric_verbal_label,
       v.name AS selected_numeric_verbal_name,
       CASE WHEN g.source_priority=1 THEN (g.entry_offset_min IS NOT NULL)::integer
            WHEN g.source_priority=2 THEN (COALESCE(d.component_entry_known_n,0)=3)::integer
       END AS all_used_entries_known,
       CASE WHEN r.gcs_total IS NOT NULL AND x.gcs_total IS NOT NULL
            THEN (r.gcs_total<>x.gcs_total)::integer END AS recorded_vs_sum_disagreement
FROM gcs_at_offset g
LEFT JOIN gcs_total_recorded r USING (variant_cutoff,patientunitstayid,offset_min)
LEFT JOIN gcs_component_total x USING (variant_cutoff,patientunitstayid,offset_min)
LEFT JOIN gcs_components_at_offset e USING (variant_cutoff,patientunitstayid,offset_min)
LEFT JOIN component_entries d USING (variant_cutoff,patientunitstayid,offset_min)
LEFT JOIN tmp_eicu_d_nurse v ON v.patientunitstayid=g.patientunitstayid
                             AND v.offset_min=g.offset_min
                             AND v.nursingchartid=d.verbal_chart_id;
CREATE UNIQUE INDEX tmp_eicu_d_gcs_offsets_idx
 ON tmp_eicu_d_gcs_offsets(variant_cutoff,patientunitstayid,offset_min);
ANALYZE tmp_eicu_d_gcs_offsets;

-- STEP 8. Select latest original GCS and latest entry-restricted proxy per cutoff.
CREATE TEMP TABLE tmp_eicu_d_targets ON COMMIT PRESERVE ROWS AS
SELECT c.patientunitstayid,k.cutoff_min,
       g.gcs_total AS gcs_last,g.offset_min AS gcs_offset_min,
       (k.cutoff_min-g.offset_min)/60.0 AS gcs_age_hours,
       g.entry_offset_min AS selected_entry_offset_min,
       g.gcs_source,g.recorded_total_at_offset,g.component_sum_at_offset,
       g.gcs_eye AS gcs_eye_at_offset,g.gcs_verbal AS gcs_verbal_at_offset,
       g.gcs_motor AS gcs_motor_at_offset,
       CASE WHEN g.source_priority=2 THEN g.gcs_eye END AS gcs_eye_used_in_sum,
       CASE WHEN g.source_priority=2 THEN g.gcs_verbal END AS gcs_verbal_used_in_sum,
       CASE WHEN g.source_priority=2 THEN g.gcs_motor END AS gcs_motor_used_in_sum,
       g.numeric_component_n,g.component_entry_known_n,
       g.eye_entry_offset,g.verbal_entry_offset,g.motor_entry_offset,
       g.selected_numeric_verbal_raw_value,g.selected_numeric_verbal_label,g.selected_numeric_verbal_name,
       CASE WHEN g.gcs_verbal IS NOT NULL THEN (g.gcs_verbal=1)::integer END AS verbal_at_offset_is1,
       CASE WHEN g.source_priority=2 THEN (g.gcs_verbal=1)::integer END AS verbal_used_in_sum_is1,
       g.recorded_vs_sum_disagreement,g.all_used_entries_known,
       CASE WHEN g.gcs_total IS NOT NULL THEN (g.entry_offset_min>k.cutoff_min)::integer END AS selected_known_entry_after_cutoff,
       CASE WHEN g.gcs_total IS NOT NULL THEN (g.all_used_entries_known=0)::integer END AS selected_entry_information_incomplete,
       q.gcs_total AS entryrestricted_gcs_last,q.offset_min AS entryrestricted_gcs_offset_min,
       q.gcs_source AS entryrestricted_gcs_source,
       (g.gcs_total IS DISTINCT FROM q.gcs_total)::integer AS entryrestricted_value_difference,
       (g.offset_min IS DISTINCT FROM q.offset_min)::integer AS entryrestricted_time_difference,
       CASE WHEN g.gcs_total IS NULL THEN 'missing'
            WHEN q.gcs_total IS NULL THEN 'observed_to_missing'
            WHEN g.gcs_total<>q.gcs_total THEN 'changed_value'
            WHEN g.offset_min<>q.offset_min THEN 'same_value_different_time'
            ELSE 'same_value_same_time' END AS entryrestricted_comparison
FROM tmp_eicu_l24_cohort c
CROSS JOIN (VALUES (720),(1440)) k(cutoff_min)
LEFT JOIN LATERAL (
    SELECT * FROM tmp_eicu_d_gcs_offsets g
    WHERE g.variant_cutoff=0 AND g.patientunitstayid=c.patientunitstayid
      AND g.offset_min BETWEEN 0 AND k.cutoff_min
    ORDER BY g.offset_min DESC,g.entry_offset_min DESC NULLS LAST,
             g.nursingchartid DESC NULLS LAST,g.source_priority ASC LIMIT 1
) g ON TRUE
LEFT JOIN LATERAL (
    SELECT * FROM tmp_eicu_d_gcs_offsets q
    WHERE q.variant_cutoff=k.cutoff_min AND q.patientunitstayid=c.patientunitstayid
      AND q.offset_min BETWEEN 0 AND k.cutoff_min
    ORDER BY q.offset_min DESC,q.entry_offset_min DESC NULLS LAST,
             q.nursingchartid DESC NULLS LAST,q.source_priority ASC LIMIT 1
) q ON TRUE;
CREATE UNIQUE INDEX tmp_eicu_d_targets_idx ON tmp_eicu_d_targets(patientunitstayid,cutoff_min);
ANALYZE tmp_eicu_d_targets;

-- STEP 9. Window-level documentation and same-offset context, including
-- nonnumeric airway/medication markers excluded by the original numeric rule.
CREATE TEMP TABLE tmp_eicu_d_window ON COMMIT PRESERVE ROWS AS
SELECT t.patientunitstayid,t.cutoff_min,
       a.*, b.*, z.*,
       CASE WHEN t.gcs_last IS NOT NULL THEN 'valid_gcs_observed'
            WHEN a.original_raw_rows_n=0 AND a.expanded_only_rows_n=0 THEN 'no_audited_gcs_documentation'
            WHEN a.original_raw_rows_n=0 THEN 'expanded_labels_only'
            ELSE 'original_scope_but_no_valid_total_or_complete_numeric_components' END AS gcs_availability_qc
FROM tmp_eicu_d_targets t
LEFT JOIN LATERAL (
    SELECT COUNT(*) FILTER (WHERE n.original_scope)::integer AS original_raw_rows_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.original_scope)::integer AS original_raw_offsets_n,
           COUNT(*) FILTER (WHERE NOT n.original_scope)::integer AS expanded_only_rows_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE NOT n.original_scope)::integer AS expanded_only_offsets_n,
           MAX(n.offset_min) FILTER (WHERE n.original_scope) AS latest_original_raw_offset,
           MAX(n.offset_min) AS latest_audited_raw_offset,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.role_qc='total' AND n.numeric_value BETWEEN 3 AND 15 AND n.original_scope)::integer AS numeric_recorded_total_offsets_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.role_qc='verbal' AND n.numeric_value BETWEEN 1 AND 5 AND n.original_scope)::integer AS original_numeric_verbal_offsets_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.verbal_numeric1_flag)::integer AS verbal_numeric1_offsets_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.verbal_nonnumeric_flag)::integer AS verbal_nonnumeric_offsets_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.airway_text_flag)::integer AS airway_text_offsets_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.airway_text_flag AND NOT n.original_scope)::integer AS expanded_only_airway_text_offsets_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.unable_text_flag)::integer AS unable_text_offsets_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.medication_text_flag)::integer AS medication_text_offsets_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.original_scope AND n.entry_offset_min>t.cutoff_min)::integer AS original_late_entry_offsets_n,
           COUNT(DISTINCT n.offset_min) FILTER (WHERE n.original_scope AND n.entry_offset_min IS NULL)::integer AS original_unknown_entry_offsets_n,
           COUNT(*) FILTER (WHERE n.original_scope AND n.role_qc<>'other' AND n.numeric_value IS NOT NULL AND n.numeric_value<>TRUNC(n.numeric_value))::integer AS original_fractional_numeric_rows_n,
           STRING_AGG(DISTINCT n.label||' / '||n.name, ' | ' ORDER BY n.label||' / '||n.name) AS raw_label_name_list,
           STRING_AGG(DISTINCT n.raw_value, ' | ' ORDER BY n.raw_value)
              FILTER (WHERE n.role_qc='verbal' AND n.raw_value<>'' AND n.numeric_value IS NULL) AS verbal_nonnumeric_values,
           STRING_AGG(DISTINCT n.raw_value, ' | ' ORDER BY n.raw_value)
              FILTER (WHERE n.role_qc='total' AND n.raw_value<>'' AND n.numeric_value IS NULL) AS total_nonnumeric_values,
           STRING_AGG(DISTINCT n.raw_value, ' | ' ORDER BY n.raw_value)
              FILTER (WHERE n.airway_text_flag OR n.unable_text_flag OR n.medication_text_flag) AS airway_unable_medication_text_values
    FROM tmp_eicu_d_nurse n
    WHERE n.patientunitstayid=t.patientunitstayid AND n.offset_min BETWEEN 0 AND t.cutoff_min
) a ON TRUE
LEFT JOIN LATERAL (
    SELECT COUNT(*)::integer AS valid_gcs_offsets_n,
           COUNT(*) FILTER (WHERE g.source_priority=1)::integer AS recorded_total_selected_offsets_n,
           COUNT(*) FILTER (WHERE g.source_priority=2)::integer AS reconstructed_total_selected_offsets_n,
           COUNT(*) FILTER (WHERE g.component_sum_at_offset IS NOT NULL)::integer AS complete_numeric_component_offsets_n,
           COUNT(*) FILTER (WHERE g.recorded_vs_sum_disagreement=1)::integer AS recorded_vs_sum_conflict_offsets_n
    FROM tmp_eicu_d_gcs_offsets g
    WHERE g.variant_cutoff=0 AND g.patientunitstayid=t.patientunitstayid
      AND g.offset_min BETWEEN 0 AND t.cutoff_min
) b ON TRUE
LEFT JOIN LATERAL (
    SELECT CASE WHEN t.gcs_offset_min IS NOT NULL THEN COUNT(*)::integer END AS selected_offset_raw_rows_n,
           CASE WHEN t.gcs_offset_min IS NOT NULL THEN COUNT(*) FILTER (WHERE n.airway_text_flag)::integer END AS selected_offset_airway_text_rows_n,
           CASE WHEN t.gcs_offset_min IS NOT NULL THEN COUNT(*) FILTER (WHERE n.unable_text_flag)::integer END AS selected_offset_unable_text_rows_n,
           CASE WHEN t.gcs_offset_min IS NOT NULL THEN COUNT(*) FILTER (WHERE n.medication_text_flag)::integer END AS selected_offset_medication_text_rows_n,
           CASE WHEN t.gcs_offset_min IS NOT NULL THEN COUNT(DISTINCT n.numeric_value) FILTER (WHERE n.original_scope AND n.role_qc='total' AND n.numeric_value BETWEEN 3 AND 15)::integer END AS selected_offset_distinct_total_values_n,
           CASE WHEN t.gcs_offset_min IS NOT NULL THEN COUNT(DISTINCT n.numeric_value) FILTER (WHERE n.original_scope AND n.role_qc='verbal' AND n.numeric_value BETWEEN 1 AND 5)::integer END AS selected_offset_distinct_verbal_values_n,
           STRING_AGG(DISTINCT n.label||'/'||n.name||'='||n.raw_value, ' | ' ORDER BY n.label||'/'||n.name||'='||n.raw_value)
             FILTER (WHERE n.role_qc IN ('total','verbal')) AS selected_offset_total_verbal_records,
           STRING_AGG(DISTINCT n.raw_value, ' | ' ORDER BY n.raw_value)
             FILTER (WHERE n.airway_text_flag OR n.unable_text_flag OR n.medication_text_flag) AS selected_offset_special_text_values
    FROM tmp_eicu_d_nurse n
    WHERE n.patientunitstayid=t.patientunitstayid AND n.offset_min=t.gcs_offset_min
) z ON TRUE;
CREATE UNIQUE INDEX tmp_eicu_d_window_idx ON tmp_eicu_d_window(patientunitstayid,cutoff_min);
ANALYZE tmp_eicu_d_window;

-- ============================================================================
-- STEP 10. Original respiratory evidence mappings (EICU-02), unchanged.
-- Materialize once; reuse for cutoff and GCS-time support proxies.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_d_resp_states ON COMMIT PRESERVE ROWS AS
WITH eligible_stays AS (SELECT patientunitstayid FROM tmp_eicu_l24_cohort),
respchart_events AS MATERIALIZED (
    SELECT
        rc.patientunitstayid,
        COALESCE(
            rc.respchartoffset,
            rc.respchartentryoffset
        )::integer AS offset_min,
        LOWER(
            TRIM(COALESCE(rc.respchartvaluelabel, ''))
        ) AS label,
        LOWER(
            TRIM(COALESCE(rc.respchartvalue, ''))
        ) AS value
    FROM eicu_crd.respiratorycharting AS rc
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = rc.patientunitstayid
    WHERE COALESCE(
              rc.respchartoffset,
              rc.respchartentryoffset
          ) BETWEEN 0 AND 1440
),

-- ============================================================================
-- Classify explicit respiratory-support evidence.
--
-- is_active_imv:
--   Explicit invasive ventilator device, active ventilator status, or invasive
--   ventilator mode. Explicit NIV terms are excluded.
--
-- is_active_niv:
--   Explicit NIV/BiPAP/AVAPS/non-invasive CPAP device evidence.
--
-- is_explicit_not_imv:
--   Explicit ventilator stop/extubation or a clearly non-invasive/non-ventilator
--   oxygen-delivery device. This is used to override earlier IMV evidence.
-- ============================================================================
respchart_classified AS (
    SELECT
        patientunitstayid,
        offset_min,
        label,
        value,

        CASE
            WHEN
                value NOT IN (
                    '', 'off', 'none', 'no', 'stopped', 'stop',
                    'discontinued', 'not in use'
                )
                AND value NOT LIKE '%turned off%'
                AND value NOT LIKE '%not using%'
                AND value NOT LIKE '%discontinue%'
                AND value NOT LIKE '%extubat%'
                AND value NOT LIKE '%non-invasive%'
                AND value NOT LIKE '%non invasive%'
                AND value NOT LIKE '%bipap%'
                AND value NOT LIKE '%bi-pap%'
                AND value NOT LIKE '%avaps%'
                AND (
                    (
                        label IN ('o2 device', 'oxygen delivery method')
                        AND value IN (
                            'ventilator',
                            'mechanical ventilator'
                        )
                    )
                    OR (
                        label LIKE '%oxygen delivery%'
                        AND value LIKE '%mechanical ventilator%'
                    )
                    OR (
                        label LIKE '%o2 device%'
                        AND value = 'ventilator'
                    )
                    OR label LIKE '%mechanical ventilator mode%'
                    OR (
                        label LIKE '%vent on/off%'
                        AND value IN (
                            'start', 'started', 'continued',
                            'continue', 'on'
                        )
                    )
                    OR label LIKE '%adult con pt/vent%'
                    OR (
                        label LIKE '%ventilator support mode%'
                        AND (
                               value LIKE '%assist control%'
                            OR value LIKE '%assist-control%'
                            OR value LIKE '%volume control%'
                            OR value LIKE '%pressure control%'
                            OR value LIKE '%controlled mechanical%'
                            OR value LIKE '%prvc%'
                            OR value LIKE '%simv%'
                            OR value LIKE '%cmv%'
                            OR value ~
                               '(^|[^a-z])(a/c|ac|vc|pc)([^a-z]|$)'
                        )
                    )
                )
            THEN 1
            ELSE 0
        END AS is_active_imv,

        CASE
            WHEN
                value NOT IN (
                    '', 'off', 'none', 'no', 'stopped', 'stop',
                    'discontinued', 'not in use', 'room air'
                )
                AND value NOT LIKE '%turned off%'
                AND value NOT LIKE '%not using%'
                AND value NOT LIKE '%discontinue%'
                AND (
                       label IN (
                           'non-invasive ventilation mode',
                           'non invasive ventilation mode',
                           'bipap delivery mode'
                       )
                    OR label LIKE '%non-invasive%'
                    OR label LIKE '%non invasive%'
                    OR label LIKE '%bipap%'
                    OR label LIKE '%bi-pap%'
                    OR value LIKE '%non-invasive%'
                    OR value LIKE '%non invasive%'
                    OR value LIKE '%bipap%'
                    OR value LIKE '%bi-pap%'
                    OR value LIKE '%avaps%'
                    OR value LIKE '%facial bipap mask%'
                    OR value LIKE '%nasal bipap mask%'
                    OR (
                        label IN (
                            'o2 device',
                            'oxygen delivery method',
                            'oxygen delivery device'
                        )
                        AND value ~
                            '(^|[^a-z])cpap([^a-z]|$)'
                    )
                )
            THEN 1
            ELSE 0
        END AS is_active_niv,

        CASE
            WHEN
                   value IN (
                       'off', 'none', 'no', 'stopped', 'stop',
                       'discontinued', 'not in use', 'room air'
                   )
                OR value LIKE '%turned off%'
                OR value LIKE '%not using%'
                OR value LIKE '%discontinue%'
                OR value LIKE '%extubat%'
                OR (
                    (
                        label IN (
                            'o2 device',
                            'oxygen delivery method',
                            'oxygen delivery device'
                        )
                        OR label LIKE '%o2 device%'
                        OR label LIKE '%oxygen delivery%'
                    )
                    AND (
                           value LIKE '%room air%'
                        OR value LIKE '%nasal cannula%'
                        OR value LIKE '%high flow nasal%'
                        OR value LIKE '%hfnc%'
                        OR value LIKE '%non-rebreather%'
                        OR value LIKE '%nonrebreather%'
                        OR value LIKE '%simple mask%'
                        OR value LIKE '%face mask%'
                        OR value LIKE '%aerosol mask%'
                        OR value LIKE '%venturi%'
                        OR value LIKE '%trach collar%'
                        OR value LIKE '%tracheostomy collar%'
                        OR value LIKE '%t-piece%'
                        OR value LIKE '%t piece%'
                    )
                )
            THEN 1
            ELSE 0
        END AS is_explicit_not_imv

    FROM respchart_events
),

-- ============================================================================
-- Collapse multiple rows at the same offset into one respiratory-support state.
-- IMV receives priority only when explicit IMV evidence exists at that same
-- offset. The overlap flag is retained for QC.
-- ============================================================================
resp_state_at_offset AS (
    SELECT
        patientunitstayid,
        offset_min,
        MAX(is_active_imv)::integer AS has_imv_evidence,
        MAX(is_active_niv)::integer AS has_niv_evidence,
        MAX(is_explicit_not_imv)::integer AS has_not_imv_evidence,
        CASE
            WHEN MAX(is_active_imv) = 1 THEN 'IMV'
            WHEN MAX(is_active_niv) = 1 THEN 'NIV'
            WHEN MAX(is_explicit_not_imv) = 1 THEN 'NOT_IMV'
            ELSE NULL
        END AS support_state
    FROM respchart_classified
    GROUP BY
        patientunitstayid,
        offset_min
    HAVING
           MAX(is_active_imv) = 1
        OR MAX(is_active_niv) = 1
        OR MAX(is_explicit_not_imv) = 1
)
SELECT * FROM resp_state_at_offset;
CREATE UNIQUE INDEX tmp_eicu_d_resp_states_idx ON tmp_eicu_d_resp_states(patientunitstayid,offset_min);
ANALYZE tmp_eicu_d_resp_states;

CREATE TEMP TABLE tmp_eicu_d_vent_intervals ON COMMIT PRESERVE ROWS AS
WITH eligible_stays AS (SELECT patientunitstayid FROM tmp_eicu_l24_cohort),
respiratorycare_intervals AS MATERIALIZED (
    SELECT
        rc.patientunitstayid,
        rc.ventstartoffset::integer AS start_offset_min,
        NULLIF(rc.ventendoffset, 0)::integer AS end_offset_min,
        'current_vent_interval'::text AS interval_source
    FROM eicu_crd.respiratorycare AS rc
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = rc.patientunitstayid
    WHERE rc.ventstartoffset IS NOT NULL

    UNION ALL

    SELECT
        rc.patientunitstayid,
        rc.priorventstartoffset::integer AS start_offset_min,
        NULLIF(rc.priorventendoffset, 0)::integer AS end_offset_min,
        'prior_vent_interval'::text AS interval_source
    FROM eicu_crd.respiratorycare AS rc
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = rc.patientunitstayid
    WHERE rc.priorventstartoffset IS NOT NULL
),

valid_respiratorycare_intervals AS (
    SELECT
        patientunitstayid,
        start_offset_min,
        end_offset_min,
        interval_source
    FROM respiratorycare_intervals
    WHERE
        (
            end_offset_min IS NULL
            OR end_offset_min >= start_offset_min
        )
      AND start_offset_min <= 1440
)
SELECT * FROM valid_respiratorycare_intervals;
CREATE INDEX tmp_eicu_d_vent_intervals_idx ON tmp_eicu_d_vent_intervals(patientunitstayid,start_offset_min);
ANALYZE tmp_eicu_d_vent_intervals;

CREATE TEMP TABLE tmp_eicu_d_airway ON COMMIT PRESERVE ROWS AS
WITH eligible_stays AS (SELECT patientunitstayid FROM tmp_eicu_l24_cohort),
invasive_airway_events AS MATERIALIZED (
    SELECT
        rc.patientunitstayid,
        COALESCE(
            rc.respcarestatusoffset,
            rc.ventstartoffset
        )::integer AS offset_min,
        LOWER(TRIM(COALESCE(rc.airwaytype, ''))) AS airwaytype
    FROM eicu_crd.respiratorycare AS rc
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = rc.patientunitstayid
    WHERE COALESCE(
              rc.respcarestatusoffset,
              rc.ventstartoffset
          ) BETWEEN 0 AND 1440
      AND rc.airwaytype IS NOT NULL
      AND (
            LOWER(TRIM(rc.airwaytype)) IN (
                'oral ett',
                'nasal ett',
                'cricothyrotomy',
                'double-lumen tube'
            )
            OR LOWER(TRIM(rc.airwaytype)) LIKE '%endotracheal%'
            OR LOWER(TRIM(rc.airwaytype)) LIKE '%oral ett%'
            OR LOWER(TRIM(rc.airwaytype)) LIKE '%nasal ett%'
          )
)
SELECT * FROM invasive_airway_events;
CREATE INDEX tmp_eicu_d_airway_idx ON tmp_eicu_d_airway(patientunitstayid,offset_min);
ANALYZE tmp_eicu_d_airway;

-- STEP 11. Apply the original 4-hour IMV hierarchy at both model cutoffs and
-- each selected GCS observation time. No new definition of IMV is introduced.
CREATE TEMP TABLE tmp_eicu_d_support ON COMMIT PRESERVE ROWS AS
SELECT t.patientunitstayid,t.cutoff_min,k.context,k.target_offset_min,
       CASE WHEN k.target_offset_min IS NULL THEN NULL
            WHEN r.support_state IN ('NIV','NOT_IMV') THEN 0
            WHEN r.support_state='IMV' THEN 1
            WHEN iv.interval_n>0 THEN 1
            WHEN aw.airway_n>0 THEN 1 ELSE 0 END::integer AS imv_status,
       CASE WHEN k.target_offset_min IS NULL THEN NULL
            WHEN r.support_state IS NOT NULL THEN 'latest_respchart_state'
            WHEN iv.interval_n>0 THEN 'respiratorycare_interval'
            WHEN aw.airway_n>0 THEN 'recent_invasive_airway'
            ELSE 'no_active_imv_evidence' END AS imv_source,
       r.support_state AS latest_support_state,
       r.offset_min AS latest_support_offset_min,
       r.has_imv_evidence,r.has_niv_evidence,r.has_not_imv_evidence,
       CASE WHEN r.support_state IS NOT NULL THEN (r.has_imv_evidence=1 AND r.has_niv_evidence=1)::integer END AS same_offset_imv_niv_overlap,
       CASE WHEN k.target_offset_min IS NOT NULL THEN iv.interval_n END AS matching_vent_interval_n,
       CASE WHEN k.target_offset_min IS NOT NULL THEN iv.closed_interval_n END AS matching_closed_vent_interval_n,
       CASE WHEN k.target_offset_min IS NOT NULL THEN iv.open_interval_n END AS matching_open_vent_interval_n,
       CASE WHEN k.target_offset_min IS NOT NULL THEN aw.airway_n END AS recent_invasive_airway_n,
       aw.latest_airway_offset,aw.recent_airway_types,
       CASE WHEN k.target_offset_min IS NULL THEN NULL
            WHEN r.support_state IS NULL AND iv.interval_n=0 AND aw.airway_n=0 THEN 1
            ELSE 0 END::integer AS no_direct_imv_status_evidence
FROM tmp_eicu_d_targets t
CROSS JOIN LATERAL (VALUES ('cutoff',t.cutoff_min),('gcs_time',t.gcs_offset_min)) k(context,target_offset_min)
LEFT JOIN LATERAL (
    SELECT * FROM tmp_eicu_d_resp_states r
    WHERE r.patientunitstayid=t.patientunitstayid
      AND r.offset_min BETWEEN k.target_offset_min-240 AND k.target_offset_min
    ORDER BY r.offset_min DESC LIMIT 1
) r ON TRUE
LEFT JOIN LATERAL (
    SELECT COUNT(*)::integer AS interval_n,
           COUNT(*) FILTER (WHERE i.end_offset_min IS NOT NULL)::integer AS closed_interval_n,
           COUNT(*) FILTER (WHERE i.end_offset_min IS NULL)::integer AS open_interval_n
    FROM tmp_eicu_d_vent_intervals i
    WHERE i.patientunitstayid=t.patientunitstayid
      AND ((i.start_offset_min<=k.target_offset_min AND i.end_offset_min IS NOT NULL
             AND i.end_offset_min>=k.target_offset_min)
           OR (i.start_offset_min BETWEEN k.target_offset_min-240 AND k.target_offset_min
             AND i.end_offset_min IS NULL))
) iv ON TRUE
LEFT JOIN LATERAL (
    SELECT COUNT(*)::integer AS airway_n,MAX(a.offset_min) AS latest_airway_offset,
           STRING_AGG(DISTINCT a.airwaytype, ' | ' ORDER BY a.airwaytype) AS recent_airway_types
    FROM tmp_eicu_d_airway a
    WHERE a.patientunitstayid=t.patientunitstayid
      AND a.offset_min BETWEEN k.target_offset_min-240 AND k.target_offset_min
) aw ON TRUE;
CREATE UNIQUE INDEX tmp_eicu_d_support_idx ON tmp_eicu_d_support(patientunitstayid,cutoff_min,context);
ANALYZE tmp_eicu_d_support;

-- STEP 12. APACHE first-day documentation QC only. No timed GCS substitution.
-- Known fields already used successfully in EICU-B-v2. Do not arbitrarily select
-- a row if the source ever contains duplicates. Retain row count and raw values.
CREATE TEMP TABLE tmp_eicu_d_apache ON COMMIT PRESERVE ROWS AS
WITH a AS (
  SELECT c.patientunitstayid,COUNT(ap.apacheapsvarid)::integer AS apache_row_n,
         CASE WHEN COUNT(ap.apacheapsvarid)=1 THEN MAX(ap.eyes) END AS apache_eyes,
         CASE WHEN COUNT(ap.apacheapsvarid)=1 THEN MAX(ap.verbal) END AS apache_verbal,
         CASE WHEN COUNT(ap.apacheapsvarid)=1 THEN MAX(ap.motor) END AS apache_motor,
         CASE WHEN COUNT(ap.apacheapsvarid)=1 THEN MAX(ap.meds) END AS apache_meds,
         CASE WHEN COUNT(ap.apacheapsvarid)=1 THEN MAX(ap.intubated) END AS apache_intubated_at_worst_abg,
         CASE WHEN COUNT(ap.apacheapsvarid)=1 THEN MAX(ap.vent) END AS apache_vent_at_worst_rr
  FROM tmp_eicu_l24_cohort c
  LEFT JOIN eicu_crd.apacheapsvar ap ON ap.patientunitstayid=c.patientunitstayid
  GROUP BY c.patientunitstayid
)
SELECT a.*,
       CASE WHEN COALESCE(apache_meds,0)=0 AND apache_eyes BETWEEN 1 AND 4
             AND apache_verbal BETWEEN 1 AND 5 AND apache_motor BETWEEN 1 AND 6
            THEN (apache_eyes+apache_verbal+apache_motor)::integer END AS apache_gcs_firstday_qc,
       CASE WHEN apache_row_n=1 AND apache_meds=1 THEN 1
            WHEN apache_row_n=1 AND apache_meds=0 THEN 0 END::integer AS apache_meds_unscorable_qc
FROM a;
CREATE UNIQUE INDEX tmp_eicu_d_apache_idx ON tmp_eicu_d_apache(patientunitstayid);
ANALYZE tmp_eicu_d_apache;

-- STEP 13. Combine GCS, documentation and respiratory context, one row per
-- stay/cutoff, then pivot explicitly into the final one-row-per-stay output.
CREATE TEMP TABLE tmp_eicu_d_long ON COMMIT PRESERVE ROWS AS
SELECT
    t.patientunitstayid,
    t.cutoff_min,
    t.gcs_last,
    t.gcs_offset_min,
    t.gcs_age_hours,
    t.selected_entry_offset_min,
    t.gcs_source,
    t.recorded_total_at_offset,
    t.component_sum_at_offset,
    t.gcs_eye_at_offset,
    t.gcs_verbal_at_offset,
    t.gcs_motor_at_offset,
    t.gcs_eye_used_in_sum,
    t.gcs_verbal_used_in_sum,
    t.gcs_motor_used_in_sum,
    t.numeric_component_n,
    t.component_entry_known_n,
    t.eye_entry_offset,
    t.verbal_entry_offset,
    t.motor_entry_offset,
    t.selected_numeric_verbal_raw_value,
    t.selected_numeric_verbal_label,
    t.selected_numeric_verbal_name,
    t.verbal_at_offset_is1,
    t.verbal_used_in_sum_is1,
    t.recorded_vs_sum_disagreement,
    t.all_used_entries_known,
    t.selected_known_entry_after_cutoff,
    t.selected_entry_information_incomplete,
    t.entryrestricted_gcs_last,
    t.entryrestricted_gcs_offset_min,
    t.entryrestricted_gcs_source,
    t.entryrestricted_value_difference,
    t.entryrestricted_time_difference,
    t.entryrestricted_comparison,
    w.original_raw_rows_n,
    w.original_raw_offsets_n,
    w.expanded_only_rows_n,
    w.expanded_only_offsets_n,
    w.latest_original_raw_offset,
    w.latest_audited_raw_offset,
    w.numeric_recorded_total_offsets_n,
    w.original_numeric_verbal_offsets_n,
    w.verbal_numeric1_offsets_n,
    w.verbal_nonnumeric_offsets_n,
    w.airway_text_offsets_n,
    w.expanded_only_airway_text_offsets_n,
    w.unable_text_offsets_n,
    w.medication_text_offsets_n,
    w.original_late_entry_offsets_n,
    w.original_unknown_entry_offsets_n,
    w.original_fractional_numeric_rows_n,
    w.raw_label_name_list,
    w.verbal_nonnumeric_values,
    w.total_nonnumeric_values,
    w.airway_unable_medication_text_values,
    w.valid_gcs_offsets_n,
    w.recorded_total_selected_offsets_n,
    w.reconstructed_total_selected_offsets_n,
    w.complete_numeric_component_offsets_n,
    w.recorded_vs_sum_conflict_offsets_n,
    w.selected_offset_raw_rows_n,
    w.selected_offset_airway_text_rows_n,
    w.selected_offset_unable_text_rows_n,
    w.selected_offset_medication_text_rows_n,
    w.selected_offset_distinct_total_values_n,
    w.selected_offset_distinct_verbal_values_n,
    w.selected_offset_total_verbal_records,
    w.selected_offset_special_text_values,
    w.gcs_availability_qc,
    ic.imv_status AS cutoff_imv_status,
    ic.imv_source AS cutoff_imv_source,
    ic.latest_support_state AS cutoff_latest_support_state,
    ic.latest_support_offset_min AS cutoff_latest_support_offset_min,
    ic.has_imv_evidence AS cutoff_has_imv_evidence,
    ic.has_niv_evidence AS cutoff_has_niv_evidence,
    ic.has_not_imv_evidence AS cutoff_has_not_imv_evidence,
    ic.same_offset_imv_niv_overlap AS cutoff_same_offset_imv_niv_overlap,
    ic.matching_vent_interval_n AS cutoff_matching_vent_interval_n,
    ic.matching_closed_vent_interval_n AS cutoff_matching_closed_vent_interval_n,
    ic.matching_open_vent_interval_n AS cutoff_matching_open_vent_interval_n,
    ic.recent_invasive_airway_n AS cutoff_recent_invasive_airway_n,
    ic.latest_airway_offset AS cutoff_latest_airway_offset,
    ic.recent_airway_types AS cutoff_recent_airway_types,
    ic.no_direct_imv_status_evidence AS cutoff_no_direct_imv_status_evidence,
    ig.imv_status AS gcs_time_imv_status,
    ig.imv_source AS gcs_time_imv_source,
    ig.latest_support_state AS gcs_time_latest_support_state,
    ig.latest_support_offset_min AS gcs_time_latest_support_offset_min,
    ig.has_imv_evidence AS gcs_time_has_imv_evidence,
    ig.has_niv_evidence AS gcs_time_has_niv_evidence,
    ig.has_not_imv_evidence AS gcs_time_has_not_imv_evidence,
    ig.same_offset_imv_niv_overlap AS gcs_time_same_offset_imv_niv_overlap,
    ig.matching_vent_interval_n AS gcs_time_matching_vent_interval_n,
    ig.matching_closed_vent_interval_n AS gcs_time_matching_closed_vent_interval_n,
    ig.matching_open_vent_interval_n AS gcs_time_matching_open_vent_interval_n,
    ig.recent_invasive_airway_n AS gcs_time_recent_invasive_airway_n,
    ig.latest_airway_offset AS gcs_time_latest_airway_offset,
    ig.recent_airway_types AS gcs_time_recent_airway_types,
    ig.no_direct_imv_status_evidence AS gcs_time_no_direct_imv_status_evidence
FROM tmp_eicu_d_targets t
JOIN tmp_eicu_d_window w USING(patientunitstayid,cutoff_min)
LEFT JOIN tmp_eicu_d_support ic ON ic.patientunitstayid=t.patientunitstayid
 AND ic.cutoff_min=t.cutoff_min AND ic.context='cutoff'
LEFT JOIN tmp_eicu_d_support ig ON ig.patientunitstayid=t.patientunitstayid
 AND ig.cutoff_min=t.cutoff_min AND ig.context='gcs_time';
CREATE UNIQUE INDEX tmp_eicu_d_long_idx ON tmp_eicu_d_long(patientunitstayid,cutoff_min);
ANALYZE tmp_eicu_d_long;

-- ============================================================================
-- STEP 14. Final output. All 2112 eligible stays, including missing GCS.
-- Expected original IMV at 24h: 453; exact original GCS and IMV equality
-- must be checked against the original analysis export, not merely totals.
-- ============================================================================
SELECT
    c.uniquepid AS uniquepid,
    c.patienthealthsystemstayid AS patienthealthsystemstayid,
    c.patientunitstayid AS patientunitstayid,
    q12.gcs_last AS gcs_last_12h,
    q12.gcs_offset_min AS gcs_last_offset_min_12h,
    q12.cutoff_imv_status AS imv_status_12h,
    q12.gcs_time_imv_status AS imv_at_gcs_12h,
    q24.gcs_last AS gcs_last_24h,
    q24.gcs_offset_min AS gcs_last_offset_min_24h,
    q24.cutoff_imv_status AS imv_status_24h,
    q24.gcs_time_imv_status AS imv_at_gcs_24h,
    q12.gcs_age_hours AS gcs_age_hours_12h,
    q12.selected_entry_offset_min AS selected_entry_offset_min_12h,
    q12.gcs_source AS gcs_source_12h,
    q12.recorded_total_at_offset AS recorded_total_at_offset_12h,
    q12.component_sum_at_offset AS component_sum_at_offset_12h,
    q12.gcs_eye_at_offset AS gcs_eye_at_offset_12h,
    q12.gcs_verbal_at_offset AS gcs_verbal_at_offset_12h,
    q12.gcs_motor_at_offset AS gcs_motor_at_offset_12h,
    q12.gcs_eye_used_in_sum AS gcs_eye_used_in_sum_12h,
    q12.gcs_verbal_used_in_sum AS gcs_verbal_used_in_sum_12h,
    q12.gcs_motor_used_in_sum AS gcs_motor_used_in_sum_12h,
    q12.numeric_component_n AS numeric_component_n_12h,
    q12.component_entry_known_n AS component_entry_known_n_12h,
    q12.eye_entry_offset AS eye_entry_offset_12h,
    q12.verbal_entry_offset AS verbal_entry_offset_12h,
    q12.motor_entry_offset AS motor_entry_offset_12h,
    q12.selected_numeric_verbal_raw_value AS selected_numeric_verbal_raw_value_12h,
    q12.selected_numeric_verbal_label AS selected_numeric_verbal_label_12h,
    q12.selected_numeric_verbal_name AS selected_numeric_verbal_name_12h,
    q12.verbal_at_offset_is1 AS verbal_at_offset_is1_12h,
    q12.verbal_used_in_sum_is1 AS verbal_used_in_sum_is1_12h,
    q12.recorded_vs_sum_disagreement AS recorded_vs_sum_disagreement_12h,
    q12.all_used_entries_known AS all_used_entries_known_12h,
    q12.selected_known_entry_after_cutoff AS selected_known_entry_after_cutoff_12h,
    q12.selected_entry_information_incomplete AS selected_entry_information_incomplete_12h,
    q12.entryrestricted_gcs_last AS entryrestricted_gcs_last_12h,
    q12.entryrestricted_gcs_offset_min AS entryrestricted_gcs_offset_min_12h,
    q12.entryrestricted_gcs_source AS entryrestricted_gcs_source_12h,
    q12.entryrestricted_value_difference AS entryrestricted_value_difference_12h,
    q12.entryrestricted_time_difference AS entryrestricted_time_difference_12h,
    q12.entryrestricted_comparison AS entryrestricted_comparison_12h,
    q12.original_raw_rows_n AS original_raw_rows_n_12h,
    q12.original_raw_offsets_n AS original_raw_offsets_n_12h,
    q12.expanded_only_rows_n AS expanded_only_rows_n_12h,
    q12.expanded_only_offsets_n AS expanded_only_offsets_n_12h,
    q12.latest_original_raw_offset AS latest_original_raw_offset_12h,
    q12.latest_audited_raw_offset AS latest_audited_raw_offset_12h,
    q12.numeric_recorded_total_offsets_n AS numeric_recorded_total_offsets_n_12h,
    q12.original_numeric_verbal_offsets_n AS original_numeric_verbal_offsets_n_12h,
    q12.verbal_numeric1_offsets_n AS verbal_numeric1_offsets_n_12h,
    q12.verbal_nonnumeric_offsets_n AS verbal_nonnumeric_offsets_n_12h,
    q12.airway_text_offsets_n AS airway_text_offsets_n_12h,
    q12.expanded_only_airway_text_offsets_n AS expanded_only_airway_text_offsets_n_12h,
    q12.unable_text_offsets_n AS unable_text_offsets_n_12h,
    q12.medication_text_offsets_n AS medication_text_offsets_n_12h,
    q12.original_late_entry_offsets_n AS original_late_entry_offsets_n_12h,
    q12.original_unknown_entry_offsets_n AS original_unknown_entry_offsets_n_12h,
    q12.original_fractional_numeric_rows_n AS original_fractional_numeric_rows_n_12h,
    q12.raw_label_name_list AS raw_label_name_list_12h,
    q12.verbal_nonnumeric_values AS verbal_nonnumeric_values_12h,
    q12.total_nonnumeric_values AS total_nonnumeric_values_12h,
    q12.airway_unable_medication_text_values AS airway_unable_medication_text_values_12h,
    q12.valid_gcs_offsets_n AS valid_gcs_offsets_n_12h,
    q12.recorded_total_selected_offsets_n AS recorded_total_selected_offsets_n_12h,
    q12.reconstructed_total_selected_offsets_n AS reconstructed_total_selected_offsets_n_12h,
    q12.complete_numeric_component_offsets_n AS complete_numeric_component_offsets_n_12h,
    q12.recorded_vs_sum_conflict_offsets_n AS recorded_vs_sum_conflict_offsets_n_12h,
    q12.selected_offset_raw_rows_n AS selected_offset_raw_rows_n_12h,
    q12.selected_offset_airway_text_rows_n AS selected_offset_airway_text_rows_n_12h,
    q12.selected_offset_unable_text_rows_n AS selected_offset_unable_text_rows_n_12h,
    q12.selected_offset_medication_text_rows_n AS selected_offset_medication_text_rows_n_12h,
    q12.selected_offset_distinct_total_values_n AS selected_offset_distinct_total_values_n_12h,
    q12.selected_offset_distinct_verbal_values_n AS selected_offset_distinct_verbal_values_n_12h,
    q12.selected_offset_total_verbal_records AS selected_offset_total_verbal_records_12h,
    q12.selected_offset_special_text_values AS selected_offset_special_text_values_12h,
    q12.gcs_availability_qc AS gcs_availability_qc_12h,
    q12.cutoff_imv_source AS cutoff_imv_source_12h,
    q12.cutoff_latest_support_state AS cutoff_latest_support_state_12h,
    q12.cutoff_latest_support_offset_min AS cutoff_latest_support_offset_min_12h,
    q12.cutoff_has_imv_evidence AS cutoff_has_imv_evidence_12h,
    q12.cutoff_has_niv_evidence AS cutoff_has_niv_evidence_12h,
    q12.cutoff_has_not_imv_evidence AS cutoff_has_not_imv_evidence_12h,
    q12.cutoff_same_offset_imv_niv_overlap AS cutoff_same_offset_imv_niv_overlap_12h,
    q12.cutoff_matching_vent_interval_n AS cutoff_matching_vent_interval_n_12h,
    q12.cutoff_matching_closed_vent_interval_n AS cutoff_matching_closed_vent_interval_n_12h,
    q12.cutoff_matching_open_vent_interval_n AS cutoff_matching_open_vent_interval_n_12h,
    q12.cutoff_recent_invasive_airway_n AS cutoff_recent_invasive_airway_n_12h,
    q12.cutoff_latest_airway_offset AS cutoff_latest_airway_offset_12h,
    q12.cutoff_recent_airway_types AS cutoff_recent_airway_types_12h,
    q12.cutoff_no_direct_imv_status_evidence AS cutoff_no_direct_imv_status_evidence_12h,
    q12.gcs_time_imv_source AS gcs_time_imv_source_12h,
    q12.gcs_time_latest_support_state AS gcs_time_latest_support_state_12h,
    q12.gcs_time_latest_support_offset_min AS gcs_time_latest_support_offset_min_12h,
    q12.gcs_time_has_imv_evidence AS gcs_time_has_imv_evidence_12h,
    q12.gcs_time_has_niv_evidence AS gcs_time_has_niv_evidence_12h,
    q12.gcs_time_has_not_imv_evidence AS gcs_time_has_not_imv_evidence_12h,
    q12.gcs_time_same_offset_imv_niv_overlap AS gcs_time_same_offset_imv_niv_overlap_12h,
    q12.gcs_time_matching_vent_interval_n AS gcs_time_matching_vent_interval_n_12h,
    q12.gcs_time_matching_closed_vent_interval_n AS gcs_time_matching_closed_vent_interval_n_12h,
    q12.gcs_time_matching_open_vent_interval_n AS gcs_time_matching_open_vent_interval_n_12h,
    q12.gcs_time_recent_invasive_airway_n AS gcs_time_recent_invasive_airway_n_12h,
    q12.gcs_time_latest_airway_offset AS gcs_time_latest_airway_offset_12h,
    q12.gcs_time_recent_airway_types AS gcs_time_recent_airway_types_12h,
    q12.gcs_time_no_direct_imv_status_evidence AS gcs_time_no_direct_imv_status_evidence_12h,
    q24.gcs_age_hours AS gcs_age_hours_24h,
    q24.selected_entry_offset_min AS selected_entry_offset_min_24h,
    q24.gcs_source AS gcs_source_24h,
    q24.recorded_total_at_offset AS recorded_total_at_offset_24h,
    q24.component_sum_at_offset AS component_sum_at_offset_24h,
    q24.gcs_eye_at_offset AS gcs_eye_at_offset_24h,
    q24.gcs_verbal_at_offset AS gcs_verbal_at_offset_24h,
    q24.gcs_motor_at_offset AS gcs_motor_at_offset_24h,
    q24.gcs_eye_used_in_sum AS gcs_eye_used_in_sum_24h,
    q24.gcs_verbal_used_in_sum AS gcs_verbal_used_in_sum_24h,
    q24.gcs_motor_used_in_sum AS gcs_motor_used_in_sum_24h,
    q24.numeric_component_n AS numeric_component_n_24h,
    q24.component_entry_known_n AS component_entry_known_n_24h,
    q24.eye_entry_offset AS eye_entry_offset_24h,
    q24.verbal_entry_offset AS verbal_entry_offset_24h,
    q24.motor_entry_offset AS motor_entry_offset_24h,
    q24.selected_numeric_verbal_raw_value AS selected_numeric_verbal_raw_value_24h,
    q24.selected_numeric_verbal_label AS selected_numeric_verbal_label_24h,
    q24.selected_numeric_verbal_name AS selected_numeric_verbal_name_24h,
    q24.verbal_at_offset_is1 AS verbal_at_offset_is1_24h,
    q24.verbal_used_in_sum_is1 AS verbal_used_in_sum_is1_24h,
    q24.recorded_vs_sum_disagreement AS recorded_vs_sum_disagreement_24h,
    q24.all_used_entries_known AS all_used_entries_known_24h,
    q24.selected_known_entry_after_cutoff AS selected_known_entry_after_cutoff_24h,
    q24.selected_entry_information_incomplete AS selected_entry_information_incomplete_24h,
    q24.entryrestricted_gcs_last AS entryrestricted_gcs_last_24h,
    q24.entryrestricted_gcs_offset_min AS entryrestricted_gcs_offset_min_24h,
    q24.entryrestricted_gcs_source AS entryrestricted_gcs_source_24h,
    q24.entryrestricted_value_difference AS entryrestricted_value_difference_24h,
    q24.entryrestricted_time_difference AS entryrestricted_time_difference_24h,
    q24.entryrestricted_comparison AS entryrestricted_comparison_24h,
    q24.original_raw_rows_n AS original_raw_rows_n_24h,
    q24.original_raw_offsets_n AS original_raw_offsets_n_24h,
    q24.expanded_only_rows_n AS expanded_only_rows_n_24h,
    q24.expanded_only_offsets_n AS expanded_only_offsets_n_24h,
    q24.latest_original_raw_offset AS latest_original_raw_offset_24h,
    q24.latest_audited_raw_offset AS latest_audited_raw_offset_24h,
    q24.numeric_recorded_total_offsets_n AS numeric_recorded_total_offsets_n_24h,
    q24.original_numeric_verbal_offsets_n AS original_numeric_verbal_offsets_n_24h,
    q24.verbal_numeric1_offsets_n AS verbal_numeric1_offsets_n_24h,
    q24.verbal_nonnumeric_offsets_n AS verbal_nonnumeric_offsets_n_24h,
    q24.airway_text_offsets_n AS airway_text_offsets_n_24h,
    q24.expanded_only_airway_text_offsets_n AS expanded_only_airway_text_offsets_n_24h,
    q24.unable_text_offsets_n AS unable_text_offsets_n_24h,
    q24.medication_text_offsets_n AS medication_text_offsets_n_24h,
    q24.original_late_entry_offsets_n AS original_late_entry_offsets_n_24h,
    q24.original_unknown_entry_offsets_n AS original_unknown_entry_offsets_n_24h,
    q24.original_fractional_numeric_rows_n AS original_fractional_numeric_rows_n_24h,
    q24.raw_label_name_list AS raw_label_name_list_24h,
    q24.verbal_nonnumeric_values AS verbal_nonnumeric_values_24h,
    q24.total_nonnumeric_values AS total_nonnumeric_values_24h,
    q24.airway_unable_medication_text_values AS airway_unable_medication_text_values_24h,
    q24.valid_gcs_offsets_n AS valid_gcs_offsets_n_24h,
    q24.recorded_total_selected_offsets_n AS recorded_total_selected_offsets_n_24h,
    q24.reconstructed_total_selected_offsets_n AS reconstructed_total_selected_offsets_n_24h,
    q24.complete_numeric_component_offsets_n AS complete_numeric_component_offsets_n_24h,
    q24.recorded_vs_sum_conflict_offsets_n AS recorded_vs_sum_conflict_offsets_n_24h,
    q24.selected_offset_raw_rows_n AS selected_offset_raw_rows_n_24h,
    q24.selected_offset_airway_text_rows_n AS selected_offset_airway_text_rows_n_24h,
    q24.selected_offset_unable_text_rows_n AS selected_offset_unable_text_rows_n_24h,
    q24.selected_offset_medication_text_rows_n AS selected_offset_medication_text_rows_n_24h,
    q24.selected_offset_distinct_total_values_n AS selected_offset_distinct_total_values_n_24h,
    q24.selected_offset_distinct_verbal_values_n AS selected_offset_distinct_verbal_values_n_24h,
    q24.selected_offset_total_verbal_records AS selected_offset_total_verbal_records_24h,
    q24.selected_offset_special_text_values AS selected_offset_special_text_values_24h,
    q24.gcs_availability_qc AS gcs_availability_qc_24h,
    q24.cutoff_imv_source AS cutoff_imv_source_24h,
    q24.cutoff_latest_support_state AS cutoff_latest_support_state_24h,
    q24.cutoff_latest_support_offset_min AS cutoff_latest_support_offset_min_24h,
    q24.cutoff_has_imv_evidence AS cutoff_has_imv_evidence_24h,
    q24.cutoff_has_niv_evidence AS cutoff_has_niv_evidence_24h,
    q24.cutoff_has_not_imv_evidence AS cutoff_has_not_imv_evidence_24h,
    q24.cutoff_same_offset_imv_niv_overlap AS cutoff_same_offset_imv_niv_overlap_24h,
    q24.cutoff_matching_vent_interval_n AS cutoff_matching_vent_interval_n_24h,
    q24.cutoff_matching_closed_vent_interval_n AS cutoff_matching_closed_vent_interval_n_24h,
    q24.cutoff_matching_open_vent_interval_n AS cutoff_matching_open_vent_interval_n_24h,
    q24.cutoff_recent_invasive_airway_n AS cutoff_recent_invasive_airway_n_24h,
    q24.cutoff_latest_airway_offset AS cutoff_latest_airway_offset_24h,
    q24.cutoff_recent_airway_types AS cutoff_recent_airway_types_24h,
    q24.cutoff_no_direct_imv_status_evidence AS cutoff_no_direct_imv_status_evidence_24h,
    q24.gcs_time_imv_source AS gcs_time_imv_source_24h,
    q24.gcs_time_latest_support_state AS gcs_time_latest_support_state_24h,
    q24.gcs_time_latest_support_offset_min AS gcs_time_latest_support_offset_min_24h,
    q24.gcs_time_has_imv_evidence AS gcs_time_has_imv_evidence_24h,
    q24.gcs_time_has_niv_evidence AS gcs_time_has_niv_evidence_24h,
    q24.gcs_time_has_not_imv_evidence AS gcs_time_has_not_imv_evidence_24h,
    q24.gcs_time_same_offset_imv_niv_overlap AS gcs_time_same_offset_imv_niv_overlap_24h,
    q24.gcs_time_matching_vent_interval_n AS gcs_time_matching_vent_interval_n_24h,
    q24.gcs_time_matching_closed_vent_interval_n AS gcs_time_matching_closed_vent_interval_n_24h,
    q24.gcs_time_matching_open_vent_interval_n AS gcs_time_matching_open_vent_interval_n_24h,
    q24.gcs_time_recent_invasive_airway_n AS gcs_time_recent_invasive_airway_n_24h,
    q24.gcs_time_latest_airway_offset AS gcs_time_latest_airway_offset_24h,
    q24.gcs_time_recent_airway_types AS gcs_time_recent_airway_types_24h,
    q24.gcs_time_no_direct_imv_status_evidence AS gcs_time_no_direct_imv_status_evidence_24h,
    a.apache_row_n AS apache_row_n,
    a.apache_eyes AS apache_eyes,
    a.apache_verbal AS apache_verbal,
    a.apache_motor AS apache_motor,
    a.apache_meds AS apache_meds,
    a.apache_intubated_at_worst_abg AS apache_intubated_at_worst_abg,
    a.apache_vent_at_worst_rr AS apache_vent_at_worst_rr,
    a.apache_gcs_firstday_qc AS apache_gcs_firstday_qc,
    a.apache_meds_unscorable_qc AS apache_meds_unscorable_qc,
    CASE WHEN q12.gcs_last IS NOT NULL AND q24.gcs_last IS NOT NULL THEN q24.gcs_last-q12.gcs_last END AS gcs_change_12_to_24h,
    CASE WHEN q12.gcs_offset_min IS NOT NULL AND q24.gcs_offset_min IS NOT NULL THEN (q12.gcs_offset_min=q24.gcs_offset_min)::integer END AS gcs_same_observation_12_24h,
    CASE WHEN q12.gcs_offset_min IS NOT NULL AND q24.gcs_offset_min IS NOT NULL THEN (q24.gcs_offset_min<q12.gcs_offset_min)::integer END AS gcs_time_order_violation_qc,
    CASE WHEN q12.gcs_last IS NULL AND q24.gcs_last IS NOT NULL THEN 1 ELSE 0 END::integer AS gcs_newly_available_24h,
    CASE WHEN q12.gcs_last IS NOT NULL AND q24.gcs_last IS NULL THEN 1 ELSE 0 END::integer AS gcs_lost_by_24h_qc,
    CASE WHEN q12.gcs_offset_min>720 OR q12.gcs_offset_min<0 OR q24.gcs_offset_min>1440 OR q24.gcs_offset_min<0 THEN 1 ELSE 0 END::integer AS gcs_offset_outside_window_qc,
    CASE WHEN q12.entryrestricted_gcs_offset_min>720 OR q12.entryrestricted_gcs_offset_min<0 OR q24.entryrestricted_gcs_offset_min>1440 OR q24.entryrestricted_gcs_offset_min<0 THEN 1 ELSE 0 END::integer AS entryrestricted_offset_outside_window_qc
FROM tmp_eicu_l24_cohort c
LEFT JOIN tmp_eicu_d_long q12 ON q12.patientunitstayid=c.patientunitstayid AND q12.cutoff_min=720
LEFT JOIN tmp_eicu_d_long q24 ON q24.patientunitstayid=c.patientunitstayid AND q24.cutoff_min=1440
LEFT JOIN tmp_eicu_d_apache a ON a.patientunitstayid=c.patientunitstayid
ORDER BY c.uniquepid,c.patienthealthsystemstayid,c.patientunitstayid;
